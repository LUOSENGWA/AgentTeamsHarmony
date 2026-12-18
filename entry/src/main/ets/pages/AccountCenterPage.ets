// pages/AccountCenterPage.ets —— 「账号与服务器」页（路由 'accounts'，HomePane / 「设置」页推入）
//
// 导出/导入域拆分（导出 = 当前已配置部署的快照，属当前账号域；
//   添加页还没填无可导出，只留导入）：
//   导出域回迁本页 = SettingsExportSection（导出配置（含凭据）统一规格按钮 + 落盘状态组 +
//   自持导出弹窗；connOf = 本页已保存 conn 口径 formConn()）渲染于段②保存钮之后；导入入口
//   归「添加账号与服务器」页 = SettingsImportEntry（添加表单之前）。旧
//   SettingsBackupSection（IosGroup「备份与恢复」双行 + 组标题键 at_settings_backup_title）
//   随拆行删除（键零消费）。
//
// 配置备份域整体迁「添加账号与服务器」页（pages/AccountAddPage.ets，
//   路由 'accountadd'）（导入导出属于该页）：SettingsBackupSection 渲染 / 壳宿主态
//   （gatePwSet/gatePwLegacy/gatePwGate/importGate/importDialogId/gatePwDialogId/importing）
//   / 导入 + 门密码窗口级对话框 + 8 编排方法 + SettingsReadFailCard（带导入恢复入口的
//   专卡）+ SettingsHealthBanner（配置文件损坏态横幅）全部移至该页。
//   本页 conn 读失败态 = 简卡（重试 + 指针行「请到『添加账号与服务器』页导入恢复」
//   → pushRoute('accountadd')，复用键 at_settings_read_fail_go_accounts，值已改指向新页）。
//
// 恢复账号切换交互 + 「设置」页的登录/token/admin/测试/保存搬回本页：
//   顶部段 = 当前账号卡（账号 · 部署 host 摘要）+「切换账号」按钮 → 打开 AccountCenter 窗口级
//     对话框（列表行一键切换 / 移除 / 登出当前账号；底部「添加账号」行推 'accountadd' 独立整页，
//     先关对话框再推入）。原段①页内 AccountCenter 列表区移除（列表整体进对话框）。
//   段② 地址配置表单（原样保留）+ 登录/token/admin/连通性测试/保存按钮（语义恢复）：
//   - configBody() = 完整配置体（地址字段 + controller_token = this.ctrlToken，f5 原语义）
//   - submitSave() → putConfig → upsertAccountFromDisk → rereadDisk；回填失败 → saveMsg +
//     自动 doTest()；成功 → credentialMismatchesOf 检查 → 自动 doTest()（保存后立即测草稿）
//   - doTest() = 测表单草稿（familyEntriesOf(this.formSlots, ...) 四族），只守 connReadErr
//   - applyConfigToForm() 全量回填：地址字段 + tokenSource/adminPassStored/adminUser，
//     ctrlToken/adminPass/loginUser/loginPass 置空；syncStoredFlags() = stored 标记 +
//     tokenSource + adminPassStored
//   - reloadConn() f5 语义：conn===null 时清 testRes；conn!==null 时调 probeIdentityIfNeeded()
//   - doLogin() / doVerifyToken() / doVerifyAdmin() / probeIdentityIfNeeded() / toggleDiag() /
//     gatewayUrls() 自「设置」页原样搬回
//   段③ 自检。
// 「设置」页（SettingsPage.ets）瘦身为：外观 / 账号与服务器（推本页）/ 当前连接（断开）/
//   存储管理（不再含备份域）；不再持有表单输入与保存/测试/验证动作。

import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { promptAction } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { popSelfOnBack, pushRoute, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT, StackOnlyParam } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { describeAtError } from '../services/ConnectionService';
import {
  AtConnection,
  AtMyIdentity,
  connLabel,
  emptyConnection,
  loadConnection
} from '../services/ConnectionStore';
import {
  AtConnTest,
  AtHttpError,
  AtVerifyResult,
  AtWorkbenchConfig,
  fetchWorkbenchConfig,
  matrixLogin,
  refreshMyIdentity,
  saveWorkbenchConfig,
  testAddresses,
  verifyController,
  verifyHigress
} from '../services/AtConfig';
import { showToast } from '../components/PromptUtil';
import { saveCurrentAccount } from '../services/AccountStore';
import { hostContext } from '../services/HostContext';
import { accountSummaryOf } from '../services/settings/settingsAccount';
import {
  credentialMismatchesOf,
  identityLoginTextOf,
  slotIssueText,
  slotErrTextOf,
  addrDetectHintText,
  entryAuthSlotIssueText,
  validateForSaveText,
  verifyToastFailText
} from '../services/settings/settingsText';
import { AddressDetectResult, detectAddressInput } from '../services/local/config/AddressDetect';
import {
  ConfigBodyInput,
  ConfigWriteOutcome,
  FormFill,
  FormSlot,
  configBodyOf,
  entriesSnapshotOf,
  familyEntriesOf,
  formFillOfConfig,
  gatewayUrlsOf,
  initialFormSlots,
  slotCopy,
  syncEntryAuthStoredFlags,
  syncSlotStoredFlags
} from '../services/settings/settingsForm';
import {
  ADDR_CHANGE_ECHO,
  ADDR_CHANGE_NONE,
  addressChangeKind,
  shouldApplyExternalConfig
} from '../services/settings/addressFormCore';
import {
  SettingsLoadFailCard,
  SettingsLoadingCard
} from '../components/settings/SettingsStateViews';
import {
  SettingsCredOverview,
  SettingsPathsNote
} from '../components/settings/SettingsMiscSections';
import {
  SettingsAddressModeSection,
  SettingsEntrySection,
  SettingsFamilySection
} from '../components/settings/SettingsAddressSections';
import {
  SettingsAdminSection,
  SettingsLoginSection,
  SettingsTokenSection
} from '../components/settings/SettingsAuthSections';
import { SettingsTestResult } from '../components/settings/SettingsTestResult';
import { LongActionButton } from '../components/settings/LongActionButton';
import { SettingsExportSection } from '../components/settings/SettingsExportSection';
import { AccountCenter } from '../components/account/AccountCenter';
import { SelfcheckDialog } from '../components/selfcheck/SelfcheckDialog';

@Builder
export function AccountCenterPageBuilder(_name: string, param: Object) {
  AccountCenterPage({ params: param })
}

@Component
export struct AccountCenterPage {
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

  // ── 连接/配置三态（与「设置」页同款口径）──
  @State conn: AtConnection | null = null;
  // 三态之一：磁盘有值但读失败（≠ 从未保存）——页顶提示 + 重试，不得谎报「未配置」
  @State connReadErr: string = '';
  @State cfg: AtWorkbenchConfig | null = null;
  @State loading: boolean = false;
  // 首帧 + 首轮读取完成前不渲染空表单（空表单可被用户误存 → 覆盖磁盘配置）
  @State initialLoad: boolean = true;
  // 本页是否成功取到过配置：决定「cfg 暂时为 null」是首载（显示加载占位）
  // 还是后台刷新窗口（保留表单，不闪空）
  private cfgLoaded: boolean = false;
  @State cfgErr: string = '';

  // ── 段② 地址表单草稿（原样）──
  @State formSlots: FormSlot[] = initialFormSlots();
  @State sglangEnabled: boolean = false;
  @State addressMode: string = 'auto';
  // 地址填法：unified = 统一入口（一个 URL 派生 Controller+Matrix，
  // 保存时由服务层派生）；split = 分地址高级填法（旧行为逐字节不变）。
  // 由 GET /config 的 entry_url 回填：非空 = 单入口形态。
  @State entryMode: string = 'split';
  @State entryUrl: string = '';
  // 统一入口外网入口（entry_url_wan）；空 = 旧单入口行为
  @State entryUrlWan: string = '';
  // 统一入口内/外网入口的地址鉴权草稿（FormSlot：type/user/secret/stored/storedUser；
  // url 不在此重复存——校验时与 entryUrl/entryUrlWan 拼成 SlotInput）
  @State entryAuthLan: FormSlot = new FormSlot();
  @State entryAuthWan: FormSlot = new FormSlot();
  // http(s) 自动识别提示：统一入口双槽一个提示 + 分地址槽单点提示（index=-1 无）
  @State entryDetectHint: string = '';
  @State entryDetectSlot: number = 0;
  @State slotDetectIndex: number = -1;
  @State slotDetectHint: string = '';
  // ── token/admin 已存标记 + 登录/token/admin 表单字段（自「设置」页原样搬回）──
  @State tokenSource: string = '';
  @State adminPassStored: boolean = false;
  @State ctrlToken: string = '';
  @State loginUser: string = '';
  @State loginPass: string = '';
  @State adminUser: string = '';
  @State adminPass: string = '';
  // 识别回填的「应用检测结果」守卫——记下刚回填的 URL；TextInput onChange 的回显
  // （等值/等于该值）不清提示、不标脏；用户手输改值才清提示并标脏。
  private detectAppliedValue: string = '';
  private backfillKey: string = '';
  // 表单有无未保存的用户输入（任一字段改动 → true；全量回填/整表清空 → false）。
  // 外部配置变更事件（后台写：网关自动重登等）在表单脏时只同步 stored 标记、不全量回填
  // （不抹未保存输入）；页面自身显式动作走 refreshConfig(true) 恒重回填。
  private formDirty: boolean = false;
  // 保存/地址模式写入的重入闸（覆盖到「确认覆盖」弹窗全程——saving 只覆盖网络段）
  private saveGate: boolean = false;
  // 点过保存后展示行内校验错误（未点保存时不打扰输入）
  @State validateShown: boolean = false;

  // 动作状态
  @State saving: boolean = false;
  @State saveMsg: string = '';
  @State saveMsgErr: boolean = false;
  // ── 连通性测试 + 两套验证 + 登录动作态（自「设置」页原样搬回）──
  // 一次手动测试尚未结束时，保存后自动测试排队等它结束再跑（不丢那次测试）
  private testQueued: boolean = false;
  @State testing: boolean = false;
  @State testRes: AtConnTest | null = null;
  @State testErr: string = '';
  // 展开式分步诊断（行 key 集合：族前缀|地址）
  @State diagExpanded: string[] = [];
  // 两套独立验证（Higress 账密 / Controller token）各自的状态与结果
  @State verifyingToken: boolean = false;
  @State tokenVerifyRes: AtVerifyResult | null = null;
  @State tokenVerifyErr: string = '';
  @State verifyingAdmin: boolean = false;
  @State adminVerifyRes: AtVerifyResult | null = null;
  @State adminVerifyErr: string = '';
  // 本页实例是否已发起过自身身份解析（每页一次；防 store 事件 ↔ 身份写盘循环）
  private identityProbeStarted: boolean = false;
  @State loginBusy: boolean = false;
  @State loginMsg: string = '';
  @State loginMsgErr: boolean = false;

  // ── 账号中心对话框 host（窗口级；页顶「切换账号」按钮打开）──
  private accountGate: SheetGate = new SheetGate('accounts.dialog');
  private accountDialogId: number = -1;
  // ── 自检对话框 host（窗口级；段③「运行自检」按钮打开）──
  private selfcheckGate: SheetGate = new SheetGate('accounts.selfcheck');
  private selfcheckDialogId: number = -1;

  private storeListener: Callback<emitter.EventData> = (): void => {
    this.reloadConn(true);
  };
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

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
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    this.reloadConn(false);
  }

  aboutToDisappear(): void {
    this.closeAccountCenter();
    this.closeSelfcheck();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // atColorMode 写入（EntryAbility.onConfigurationUpdate）→ 同步本页 isDark
  private onColorModeChanged(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  private async reloadConn(reset: boolean): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    // 三态读取：读失败 ≠ 从未保存。失败给页顶提示（带重试），不谎报「未配置」；
    // 从未保存（fresh）= 就地渲染空表单走首次配置流。
    try {
      this.conn = await loadConnection(ctx);
      this.connReadErr = '';
    } catch (e) {
      this.conn = null;
      this.connReadErr = (e as Error).message ? (e as Error).message : String(e);
      this.cfg = null;
      this.testRes = null;
      return;
    } finally {
      this.initialLoad = false;
    }
    if (this.conn === null) {
      this.cfg = null;
      this.cfgErr = '';
      this.cfgLoaded = false;
      this.testRes = null;
      // 断开/从未保存 = 整表回空（清掉已连接时残留的槽值）
      this.formSlots = initialFormSlots();
      this.entryMode = 'split';
      this.entryUrl = '';
      this.entryUrlWan = '';
      this.entryAuthLan = new FormSlot();
      this.entryAuthWan = new FormSlot();
      this.clearDetectHints();
      this.formDirty = false;
      this.validateShown = false;
      return;
    }
    // 已登录用户打开本页补一次 /me 身份解析（升级前的老会话没有身份缓存）；
    // 身份无变化时 refreshMyIdentity 不落盘，不产生 config rev 抖动
    this.probeIdentityIfNeeded();
    if (reset || this.cfg === null) {
      this.cfg = null;
      this.backfillKey = '';
      this.testRes = null;
      // tokenVerifyRes / adminVerifyRes / saveMsg 不在这里清：
      // 本函数会被自己的写入（保存/验证）广播的 CONN_STORE_EVENT 触发，
      // 在此清会把刚拿到的成功结果/回读提示抹掉。各动作入口自行重置。
      await this.refreshConfig();
    }
  }

  // 表单动作（保存 / 登录 / 测试 / 校验）所用连接：
  // fresh（从未保存）时用空配置兜底——首次配置流允许直接保存/登录；
  // 已保存时返回真实连接。
  private formConn(): AtConnection {
    return this.conn !== null ? this.conn : emptyConnection();
  }

  // 取配置：rev 变 → 全量回填；rev 不变 → 只同步 stored 标记。
  // forceBackfill = 页面自身显式动作（保存/409 取消/重试）恒重回填；
  // 外部配置变更事件（默认 false）仅在表单干净（!formDirty && !saveGate && !saving &&
  // !initialLoad）时全量回填；表单脏/保存闸内/保存中/初始加载中只同步 stored 标记——
  // 不抹未保存输入、不引入保存覆盖。
  // 返回 false = 本次读取失败（调用方据此提示「已保存/已放弃，但回填未完成」，
  // 不能拿一次静默失败冒充成功回填）。
  private async refreshConfig(forceBackfill: boolean = false): Promise<boolean> {
    if (this.conn === null) {
      return false;
    }
    this.loading = true;
    try {
      const c: AtWorkbenchConfig = await fetchWorkbenchConfig(this.conn);
      this.cfg = c;
      this.cfgErr = '';
      this.cfgLoaded = true;
      const revKey: string = c.configRev !== null ? c.configRev : '';
      if (this.backfillKey === revKey) {
        this.syncStoredFlags(c);
      } else if (shouldApplyExternalConfig(forceBackfill, this.formDirty, this.saveGate,
        this.saving, this.initialLoad)) {
        this.applyConfigToForm(c);
        this.backfillKey = revKey;
      } else {
        // 外部写 + 表单有未保存输入（或正处保存闸/保存中/初始加载）：不抹输入，只更新 stored 标记；
        // backfillKey 不推进（当前磁盘态尚未呈现于表单，下次干净事件仍会回填）
        this.syncStoredFlags(c);
      }
      return true;
    } catch (e) {
      // cfgErr 无条件记录（cfg 已加载时全量读取失败也要显形；保留旧 cfg 供表单继续编辑）
      this.cfgErr = describeAtError(connLabel(this.conn), e as Error);
      return false;
    } finally {
      this.loading = false;
    }
  }

  // 全量回填（含登录/token/admin 字段——自「设置」页搬回后由本页承载）
  private applyConfigToForm(c: AtWorkbenchConfig): void {
    const fill: FormFill = formFillOfConfig(c);
    this.formSlots = fill.slots;
    this.sglangEnabled = fill.sglangEnabled;
    this.addressMode = fill.addressMode;
    this.entryMode = fill.entryMode;
    this.entryUrl = fill.entryUrl;
    this.entryUrlWan = fill.entryUrlWan;
    this.entryAuthLan = slotCopy(fill.entryAuthLan);
    this.entryAuthWan = slotCopy(fill.entryAuthWan);
    this.clearDetectHints();
    this.tokenSource = fill.tokenSource;
    this.adminPassStored = fill.adminPassStored;
    this.adminUser = fill.adminUser;
    // 铁律 3：token / admin 密码空 = 保持已存 → 框恒空（占位提示「留空保持不变」）
    this.ctrlToken = '';
    this.adminPass = '';
    this.loginUser = '';
    this.loginPass = '';
    this.formDirty = false;
    this.validateShown = false;
  }

  private syncStoredFlags(c: AtWorkbenchConfig): void {
    // 只同步 stored 标记（驱动占位符）——不碰 type/user/secret（纯逻辑在 settingsForm）
    this.formSlots = syncSlotStoredFlags(this.formSlots, c);
    const ents: FormSlot[] = syncEntryAuthStoredFlags(this.entryAuthLan, this.entryAuthWan, c);
    this.entryAuthLan = ents[0];
    this.entryAuthWan = ents[1];
    this.tokenSource = c.controllerTokenSource;
    this.adminPassStored = c.adminPasswordSaved;
  }

  // 用户输入脏标记（外部配置变更事件据此跳过全量回填）
  private markDirty(): void {
    this.formDirty = true;
  }

  // 清空 http(s) 自动识别提示（回填/断开/用户改动地址时）
  private clearDetectHints(): void {
    this.entryDetectHint = '';
    this.entryDetectSlot = 0;
    this.slotDetectIndex = -1;
    this.slotDetectHint = '';
    this.detectAppliedValue = '';
  }

  // 清地址相关旧反馈（切换地址模式/填法/鉴权、编辑地址后旧校验/保存/登录/验证/测试
  // 结果不再对应当前输入，避免旧错误文案残留；下次保存/测试时再按新值重校验）。
  private clearAddressFeedback(): void {
    this.saveMsg = '';
    this.saveMsgErr = false;
    this.testRes = null;
    this.testErr = '';
    this.loginMsg = '';
    this.loginMsgErr = false;
    this.tokenVerifyRes = null;
    this.tokenVerifyErr = '';
    this.adminVerifyRes = null;
    this.adminVerifyErr = '';
  }

  // 统一入口每入口鉴权草稿编辑（整表重建换引用；secret 框恒空、stored 只记标记）
  private setEntryAuthAt(slot: number, mut: (s: FormSlot) => void): void {
    this.markDirty();
    const copy: FormSlot = slotCopy(slot === 0 ? this.entryAuthLan : this.entryAuthWan);
    mut(copy);
    if (slot === 0) {
      this.entryAuthLan = copy;
    } else {
      this.entryAuthWan = copy;
    }
  }

  private pickEntryAuthType(slot: number, type: string): void {
    const cur: FormSlot = slot === 0 ? this.entryAuthLan : this.entryAuthWan;
    if (cur.type === type) {
      // 重选同类型不清已填凭据、不清旧错
      return;
    }
    this.setEntryAuthAt(slot, (s: FormSlot): void => {
      s.type = type;
      s.user = '';
      s.secret = '';
      s.stored = false;
      s.storedUser = '';
    });
    this.clearAddressFeedback();
  }

  private setEntryAuthField(slot: number, field: string, value: string): void {
    const cur: FormSlot = slot === 0 ? this.entryAuthLan : this.entryAuthWan;
    const curVal: string = field === 'user' ? cur.user : cur.secret;
    if (value === curVal) {
      // 程序化回填/回显不标脏、不清旧错
      return;
    }
    this.setEntryAuthAt(slot, (s: FormSlot): void => {
      if (field === 'user') {
        s.user = value;
      } else {
        s.secret = value;
      }
    });
    this.clearAddressFeedback();
  }

  // 统一入口 URL 编辑（程序化回填/识别回填的 onChange 回显按 no-op/echo 处理；用户手输
  // 才清识别提示、清旧反馈并标脏）。
  private editEntryUrl(slot: number, v: string): void {
    const cur: string = slot === 0 ? this.entryUrl : this.entryUrlWan;
    const kind: string = addressChangeKind(cur, v, this.detectAppliedValue);
    if (kind === ADDR_CHANGE_NONE) {
      return;
    }
    if (kind === ADDR_CHANGE_ECHO) {
      // 识别回填回显先于状态反映：只落值（不清提示/不清旧反馈）
      this.detectAppliedValue = '';
      if (slot === 0) {
        this.entryUrl = v;
      } else {
        this.entryUrlWan = v;
      }
      return;
    }
    this.detectAppliedValue = '';
    if (slot === 0) {
      this.entryUrl = v;
    } else {
      this.entryUrlWan = v;
    }
    this.entryDetectHint = '';
    this.entryDetectSlot = slot;
    this.clearAddressFeedback();
    this.markDirty();
  }

  private onEntryUrl(v: string): void {
    this.editEntryUrl(0, v);
  }

  private onEntryUrlWan(v: string): void {
    this.editEntryUrl(1, v);
  }

  // 统一入口开关（填法切换）：清识别提示/行内校验展示/旧反馈；入口与分地址输入值保留。
  private onEntryToggle(on: boolean): void {
    const next: string = on ? 'unified' : 'split';
    if (this.entryMode === next) {
      return;
    }
    this.entryMode = next;
    this.clearDetectHints();
    this.validateShown = false;
    this.clearAddressFeedback();
    this.markDirty();
  }

  // 入口鉴权行内错误（仅点过保存后展示；URL 格式错误仍由保存校验消息承载）
  private entryAuthErrOf(isWan: boolean): string {
    if (!this.validateShown || this.entryMode !== 'unified') {
      return '';
    }
    return entryAuthSlotIssueText(isWan, isWan ? this.entryUrlWan : this.entryUrl,
      isWan ? this.entryAuthWan : this.entryAuthLan);
  }

  // 整表重建换引用（ArkUI 一级观察对 class 字段不可靠；FieldSheet 同款先例）
  private setSlotAt(index: number, mut: (s: FormSlot) => void): void {
    this.markDirty();
    const next: FormSlot[] = [];
    for (let i = 0; i < this.formSlots.length; i++) {
      const copy: FormSlot = slotCopy(this.formSlots[i]);
      if (i === index) {
        mut(copy);
      }
      next.push(copy);
    }
    this.formSlots = next;
  }

  // FamilySection 的字段编辑统一入口（field = url|user|secret）。
  // 程序化回填/识别回填的 onChange 回显（等值/等于刚回填值）按 no-op/echo 处理——
  // 不清提示、不重复标脏；用户改值才清提示/旧反馈并标脏。
  private setSlotField(index: number, field: string, value: string): void {
    if (index < 0 || index >= this.formSlots.length) {
      return;
    }
    if (field === 'url') {
      const kind: string = addressChangeKind(this.formSlots[index].url, value, this.detectAppliedValue);
      if (kind === ADDR_CHANGE_NONE) {
        return;
      }
      if (kind === ADDR_CHANGE_ECHO) {
        this.detectAppliedValue = '';
        this.setSlotAt(index, (s: FormSlot): void => {
          s.url = value;
        });
        return;
      }
      this.detectAppliedValue = '';
      if (index === this.slotDetectIndex) {
        this.slotDetectIndex = -1;
        this.slotDetectHint = '';
      }
      this.setSlotAt(index, (s: FormSlot): void => {
        s.url = value;
      });
      this.clearAddressFeedback();
      return;
    }
    const cur: string = field === 'user' ? this.formSlots[index].user : this.formSlots[index].secret;
    if (value === cur) {
      return;
    }
    this.setSlotAt(index, (s: FormSlot): void => {
      if (field === 'user') {
        s.user = value;
      } else {
        s.secret = value;
      }
    });
    this.clearAddressFeedback();
  }

  // 换槽鉴权类型（重选同类型不清已填凭据；换类型 = 该槽凭据按新类型重填）
  private setAuthType(index: number, type: string): void {
    if (index < 0 || index >= this.formSlots.length || this.formSlots[index].type === type) {
      return;
    }
    this.setSlotAt(index, (s: FormSlot): void => {
      s.type = type;
      s.user = '';
      s.secret = '';
      s.stored = false;
      s.storedUser = '';
    });
    this.clearAddressFeedback();
  }

  private familyEntries(f: number): Object[] {
    // 派生/条目构造在 services/settings/settingsForm.familyEntriesOf（保存体、连通性测试、
    // 凭据回读快照三处同源；派生规则只在服务层，不在 UI 按槽位拼 /api 前缀）。
    return familyEntriesOf(f, this.formSlots, this.entryMode, this.entryUrl, this.entryUrlWan,
      this.entryAuthLan, this.entryAuthWan);
  }

  private configBody(): Record<string, Object> {
    // 保存体（统一入口只提交 entry_url / 分地址族条目 / 清 entry_url / token 规则）在
    // services/settings/settingsForm.configBodyOf，页面只传当前状态快照。
    // 完整配置体 = 地址字段 + controller_token（空 token = 不写键 = 保持已存）。
    const inp: ConfigBodyInput = new ConfigBodyInput();
    inp.entryMode = this.entryMode;
    inp.entryUrl = this.entryUrl;
    inp.entryUrlWan = this.entryUrlWan;
    inp.entryAuthLan = this.entryAuthLan;
    inp.entryAuthWan = this.entryAuthWan;
    inp.cfgEntryUrl = this.cfg !== null ? this.cfg.entryUrl : '';
    inp.cfgEntryUrlWan = this.cfg !== null ? this.cfg.entryUrlWan : '';
    inp.cfgEntryAuthLan = this.cfg !== null ? this.cfg.entryAuthLan.type : '';
    inp.cfgEntryAuthWan = this.cfg !== null ? this.cfg.entryAuthWan.type : '';
    inp.formSlots = this.formSlots;
    inp.sglangEnabled = this.sglangEnabled;
    inp.addressMode = this.addressMode;
    inp.ctrlToken = this.ctrlToken;
    return configBodyOf(inp);
  }

  // ── http(s) 自动识别 ──────────────
  // 地址输入失焦触发（无协议才探测；带协议/空/非法不探测）：识别结果回填输入框 + 提示。
  // 迟到结果丢弃：回包时输入框内容已变 → 不覆盖用户新输入。
  private async detectEntryField(slot: number, value: string): Promise<void> {
    const raw: string = value.trim();
    if (raw.length === 0 || /^https?:\/\//i.test(raw)) {
      // 空/已带协议不探测，也不清旧提示——提示在回填后保持；用户手输改值已在
      // editEntryUrl 清提示，重复失焦（值已是 http(s)）不应把「已自动识别/兜底」提示抹掉。
      return;
    }
    const r: AddressDetectResult = await detectAddressInput(raw);
    const current: string = (slot === 0 ? this.entryUrl : this.entryUrlWan).trim();
    if (current !== raw || this.entryMode !== 'unified') {
      return;
    }
    if (!r.ok) {
      this.entryDetectHint = slotErrTextOf(r.errorCode);
      this.entryDetectSlot = slot;
      return;
    }
    // 识别回填走「应用检测结果」守卫——记下刚回填值再写状态；TextInput onChange 回显
    // 由 editEntryUrl 识别（等值/期望值）→ 不清提示；提示在回填后设置并保持。
    this.detectAppliedValue = r.url;
    if (slot === 0) {
      this.entryUrl = r.url;
    } else {
      this.entryUrlWan = r.url;
    }
    this.markDirty();
    this.clearAddressFeedback();
    this.entryDetectHint = addrDetectHintText(r);
    this.entryDetectSlot = slot;
  }

  private async detectSlotField(index: number, value: string): Promise<void> {
    const raw: string = value.trim();
    if (raw.length === 0 || /^https?:\/\//i.test(raw)) {
      // 空/已带协议不探测，也不清旧提示（提示保持；用户手输改值已在 setSlotField 清提示）
      return;
    }
    if (index >= this.formSlots.length) {
      return;
    }
    const r: AddressDetectResult = await detectAddressInput(raw);
    if (index >= this.formSlots.length || this.formSlots[index].url.trim() !== raw) {
      return;
    }
    if (!r.ok) {
      this.slotDetectIndex = index;
      this.slotDetectHint = slotErrTextOf(r.errorCode);
      return;
    }
    // 同统一入口——识别回填记下期望值，onChange 回显不清提示；提示在回填后设置
    this.detectAppliedValue = r.url;
    this.setSlotAt(index, (s: FormSlot): void => {
      s.url = r.url;
    });
    this.clearAddressFeedback();
    this.slotDetectIndex = index;
    this.slotDetectHint = addrDetectHintText(r);
  }

  // 保存前补一次 http(s) 自动识别（失焦未触发时兜底：用户直接点保存而不先离开输入框）：
  // 统一入口只探测双槽入口；分地址各槽并行探测（空槽/已带协议不探测）。识别结果先回填再校验；
  // 并行发起（单槽最坏 ~2×1.2s，多槽不累加），各槽只写自己的槽位、互不覆盖。
  private async detectBeforeSave(): Promise<void> {
    if (this.entryMode === 'unified') {
      await Promise.all([
        this.detectEntryField(0, this.entryUrl),
        this.detectEntryField(1, this.entryUrlWan)
      ]);
      return;
    }
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < this.formSlots.length; i++) {
      const raw: string = this.formSlots[i].url.trim();
      if (raw.length === 0 || /^https?:\/\//i.test(raw)) {
        continue;
      }
      tasks.push(this.detectSlotField(i, raw));
    }
    await Promise.all(tasks);
  }

  // Higress 网关候选地址（admin 验证用；派生逻辑在 services/settings/settingsForm.gatewayUrlsOf）
  private gatewayUrls(): string[] {
    return gatewayUrlsOf(this.formSlots);
  }

  // 当前账号本地名 / 部署 host / 页顶卡摘要：纯派生在 services/settings/settingsAccount，
  // 页面只保留接线。
  private accountSummary(): string {
    return accountSummaryOf(this.conn, this.cfg);
  }

  // ── AccountCenter 对话框 host（窗口级；与「设置」页 openAccountCenter 同款机制）──

  private openAccountCenter(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.accountGate, this.pageW >= BP_LG, (): void => { this.accountSheetBuilder(); }
    )).then((id: number): void => {
      this.accountDialogId = id;
      SheetDiag.log('dlg-opened', `accounts.dialog id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'accounts.dialog');
    });
  }

  private closeAccountCenter(): void {
    if (this.accountDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.accountDialogId);
      this.accountDialogId = -1;
    }
  }

  // 自检收进窗口级对话框（原段③页内 SelfcheckSection 整区移除——内容进
  // SelfcheckDialog，聊天布局诊断卡一并删除）
  private openSelfcheck(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.selfcheckGate, this.pageW >= BP_LG, (): void => { this.selfcheckSheetBuilder(); }
    )).then((id: number): void => {
      this.selfcheckDialogId = id;
      SheetDiag.log('dlg-opened', `accounts.selfcheck id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'accounts.selfcheck');
    });
  }

  private closeSelfcheck(): void {
    if (this.selfcheckDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.selfcheckDialogId);
      this.selfcheckDialogId = -1;
    }
  }

  @Builder
  selfcheckSheetBuilder() {
    SelfcheckDialog({
      onClose: (): void => {
        this.closeSelfcheck();
      }
    })
  }

  // 导入恢复在「添加账号与服务器」页（导入导出属于该页）
  // → 读失败简卡的指针行推 'accountadd'
  private openAddAccountPage(): void {
    if (this.stack === null) {
      return;
    }
    const p: StackOnlyParam = { stack: this.stack };
    pushRoute(this.stack, 'accountadd', p);
  }

  @Builder
  accountSheetBuilder() {
    AccountCenter({
      onClose: (): void => {
        this.closeAccountCenter();
      },
      onAddAccount: (): void => {
        // 添加账号 = 独立整页（pages/AccountAddPage.ets）：先关对话框再推入，避免叠层
        this.closeAccountCenter();
        if (this.stack === null) {
          return;
        }
        pushRoute(this.stack, 'accountadd', { stack: this.stack } as StackOnlyParam);
      }
    })
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private confirmDialog(message: string): Promise<boolean> {
    return new Promise<boolean>((resolve): void => {
      this.getUIContext().getPromptAction().showDialog({
        message: message,
        buttons: [
          { text: t($r('app.string.common_cancel')), color: $r('app.color.text_secondary') },
          { text: t($r('app.string.at_common_confirm')), color: this.isDark ? this.theme.accentDark : this.theme.accent }
        ]
      }).then((ret: promptAction.ShowDialogSuccessResponse): void => {
        resolve(ret.index === 1);
      }).catch((): void => {
        resolve(false);
      });
    });
  }

  // 读盘回填（页面自身动作专用）：首次保存前 conn 还是 null（磁盘上刚有配置），
  // 直接 refreshConfig 会因 conn 为空直接返回 false——补读连接后重试一次，
  // 这样「首次保存 → 表单回填 + 凭据标记刷新」与再次保存同一条路径。
  private async rereadDisk(): Promise<boolean> {
    let ok: boolean = await this.refreshConfig(true);
    if (!ok && this.conn === null) {
      await this.reloadConn(true);
      if (this.conn !== null) {
        ok = await this.refreshConfig(true);
      }
    }
    return ok;
  }

  private rereadErrText(): string {
    return this.cfgErr.length > 0 ? this.cfgErr : t($r('app.string.at_settings_load_fail'));
  }

  // 一次配置写入（rev 锁 + 409 确认覆盖）——保存与地址模式快捷写入共用。
  // 失败/取消都在这里落 saveMsg（调用方只处理成功后的回填与提示）。
  // 409 的 detail 区分「外部改动」与「磁盘不可读拒保存」，原样进确认框，
  // 用户才知道自己在覆盖什么。
  private async putConfig(body: Record<string, Object>, force: boolean): Promise<ConfigWriteOutcome> {
    const out: ConfigWriteOutcome = new ConfigWriteOutcome();
    try {
      const res = await saveWorkbenchConfig(this.formConn(),
        this.cfg === null ? null : this.cfg.configRev, force, body);
      if (this.cfg !== null && res.configRev !== null) {
        this.cfg.configRev = res.configRev;
      }
      out.ok = true;
      out.credentialCheck = res.credentialCheck;
      return out;
    } catch (e) {
      const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
      if (he !== null && he.status === 409) {
        this.saveMsg = he.detail.length > 0 ? he.detail : t($r('app.string.at_settings_save_409'));
        this.saveMsgErr = true;
        if (!force) {
          const overwrite: boolean = await this.confirmDialog(he.detail.length > 0
            ? `${he.detail}\n${t($r('app.string.at_settings_409_overwrite_q'))}`
            : t($r('app.string.at_settings_409_overwrite_q')));
          if (overwrite) {
            return this.putConfig(body, true);
          }
        }
        if (!force) {
          // 用户主动放弃本次输入 → 以磁盘态全量回填（回填失败要明说，不能假装已回填）
          const reread: boolean = await this.rereadDisk();
          this.saveMsg = reread
            ? t($r('app.string.at_settings_409_cancelled'))
            : tf($r('app.string.at_settings_409_cancelled_reread_fail'), this.rereadErrText());
          this.saveMsgErr = !reread;
        }
        // force 重发仍 409：保留表单与提示，不再二次抹掉输入
        return out;
      }
      this.saveMsg = describeAtError(connLabel(this.formConn()), e as Error);
      this.saveMsgErr = true;
      return out;
    }
  }

  // 保存（force=false 普通保存 / true 显式覆盖）：
  // 409（本页打开后配置被更新——验证/登录/外部写）不再静默抹掉表单，
  // 改弹确认：「按当前表单覆盖」→ 带 force_persist 重发；取消 → 以磁盘态回填。
  // 业界口径 = ETag/If-Match 乐观锁 + 显式 force 覆盖（同 git push --force-with-lease）。
  private async submitSave(force: boolean): Promise<void> {
    const sent: Object[][] = entriesSnapshotOf(this.formSlots, this.entryMode, this.entryUrl, this.entryUrlWan,
      this.entryAuthLan, this.entryAuthWan);
    const out: ConfigWriteOutcome = await this.putConfig(this.configBody(), force);
    if (!out.ok) {
      return;
    }
    // 账号仓库：PUT /config 保存后按磁盘最新连接 upsert（含 token / 地址 / 身份缓存），
    // 账号列表立即反映当前连接；无 Matrix 登录态时 saveCurrentAccount 自身为空操作。
    await this.upsertAccountFromDisk();
    // 页面自身动作恒回填；回填失败必须显形（否则成功文案会掩盖「表单还是旧值」）
    const reread: boolean = await this.rereadDisk();
    if (!reread) {
      this.saveMsg = tf($r('app.string.at_settings_saved_reread_fail'), this.rereadErrText());
      this.saveMsgErr = true;
      this.doTest();
      return;
    }
    const mism: string[] = out.credentialCheck !== null
      ? credentialMismatchesOf(sent, out.credentialCheck) : [];
    if (mism.length > 0) {
      this.saveMsg = tf($r('app.string.at_settings_save_credential_mismatch'), mism.join('、'));
      this.saveMsgErr = true;
    } else {
      this.saveMsg = t($r('app.string.at_settings_save_ok'));
      this.saveMsgErr = false;
    }
    // 保存后立即连通性测试（草稿凭据随测；测试自身有重入闸，见 doTest）
    this.doTest();
  }

  private async doSave(): Promise<void> {
    if (this.saveGate || this.connReadErr.length > 0) {
      return;
    }
    // 配置未加载完成（首轮读取 / 重试中 / 读取失败）→ 拒绝保存：
    // 此时表单只是初始空值，落盘会拿空值盖磁盘真配置（force 覆盖还会绕过后端护栏）
    if (this.conn !== null && this.cfg === null) {
      this.saveMsg = t($r('app.string.at_settings_not_loaded'));
      this.saveMsgErr = true;
      return;
    }
    this.saveGate = true;
    this.saving = true;
    this.saveMsg = '';
    this.saveMsgErr = false;
    try {
      // 保存前 http(s) 自动识别（无协议才探测；结果回填输入框，兜底提示保留）
      await this.detectBeforeSave();
      const problems: string[] = validateForSaveText(this.formSlots, this.entryMode, this.entryUrl,
        this.entryUrlWan, this.entryAuthLan, this.entryAuthWan);
      if (problems.length > 0) {
        this.validateShown = true;
        this.saveMsg = problems.join('；');
        this.saveMsgErr = true;
        this.toast(problems[0]);
        return;
      }
      this.validateShown = false;
      const forcePersist: boolean = this.cfg !== null && this.cfg.healthState === 'defaults-fallback';
      if (forcePersist) {
        const ok: boolean = await this.confirmDialog(t($r('app.string.at_settings_force_persist_warn')));
        if (!ok) {
          return;
        }
      }
      await this.submitSave(forcePersist);
    } finally {
      this.saving = false;
      this.saveGate = false;
    }
  }

  private async doQuickAddressMode(v: string): Promise<void> {
    if (this.connReadErr.length > 0 || this.addressMode === v || this.saveGate) {
      return;
    }
    if (this.conn !== null && this.cfg === null) {
      this.saveMsg = t($r('app.string.at_settings_not_loaded'));
      this.saveMsgErr = true;
      return;
    }
    this.saveGate = true;
    this.saving = true;
    this.saveMsg = '';
    this.saveMsgErr = false;
    const body: Record<string, Object> = { 'address_mode': v };
    try {
      const out: ConfigWriteOutcome = await this.putConfig(body, false);
      if (!out.ok) {
        return;
      }
      this.addressMode = v;
      // 切模式后旧校验/登录/验证/测试反馈不再对应当前选路 → 清掉，避免旧错误残留
      this.clearAddressFeedback();
    } finally {
      this.saving = false;
      this.saveGate = false;
    }
  }

  // 连通性测试测「表单草稿」——familyEntriesOf(this.formSlots, ...)
  // 四族条目（未保存的地址/凭据也随测；stored 槽走 `***` 占位由后端 merge 继承）。
  // 只守 connReadErr（测草稿不依赖 cfg 已加载——首次配置流允许边填边测）。
  private async doTest(): Promise<void> {
    if (this.connReadErr.length > 0) {
      return;
    }
    if (this.testing) {
      // 已有一轮在跑：登记「结束后再跑一轮」（保存后的自动测试不被静默丢掉）
      this.testQueued = true;
      return;
    }
    this.testing = true;
    this.testErr = '';
    try {
      // 统一入口形态：Higress 地址族隐藏（模型网关走 Controller 网关 API），不探测旧 Console 地址
      const gwTest: Object[] = this.entryMode === 'unified' ? [] : this.familyEntries(3);
      this.testRes = await testAddresses(this.formConn(), this.familyEntries(0), this.familyEntries(1),
        this.familyEntries(2), gwTest);
    } catch (e) {
      this.testRes = null;
      this.testErr = describeAtError(connLabel(this.formConn()), e as Error);
    } finally {
      this.testing = false;
      if (this.testQueued) {
        this.testQueued = false;
        this.doTest();
      }
    }
  }

  private failTokenVerify(e: Error): void {
    this.tokenVerifyRes = null;
    const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
    this.tokenVerifyErr = he !== null && he.detail.length > 0
      ? he.detail
      : describeAtError(connLabel(this.formConn()), e);
  }

  private failAdminVerify(e: Error): void {
    this.adminVerifyRes = null;
    const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
    this.adminVerifyErr = he !== null && he.detail.length > 0
      ? he.detail
      : describeAtError(connLabel(this.formConn()), e);
  }

  // 验证失败 → toast 短语（「点了认证却没有提示」：结果必须弹 toast，且错误可归类）。
  // status: AtHttpError 的 HTTP 码；网络层失败 / 业务 200+ok:false = 0。
  // detail: 行内展示的完整文案（原样保留，信息量更全；toast 只放分类短语）。
  // 分类：凭据（401/403/无效 token）→ 超时 → 不可达 → 服务异常（5xx）→ 兜底。
  // 插件把上游 401 包装成 200+ok:false（detail 含「token 无效」）→ 按凭据类归类。
  private async doVerifyToken(): Promise<void> {
    if (this.connReadErr.length > 0 || this.verifyingToken) {
      return;
    }
    // token 留空 = 验证已存 token（服务端继承）；无已存时服务端诚实报 400
    this.verifyingToken = true;
    this.tokenVerifyRes = null;
    this.tokenVerifyErr = '';
    try {
      this.tokenVerifyRes = await verifyController(this.formConn(), this.ctrlToken);
      if (this.tokenVerifyRes.ok) {
        // 已通过验证并被持久化：清空输入框（秘密不在界面逗留；token 状态由回填标记）
        this.ctrlToken = '';
        this.toast(t($r('app.string.at_settings_verify_toast_ok_token')));
      } else {
        this.tokenVerifyErr =
          this.tokenVerifyRes.error.length > 0 ? this.tokenVerifyRes.error : this.tokenVerifyRes.message;
        this.toast(verifyToastFailText('token', 0, this.tokenVerifyErr));
      }
    } catch (e) {
      const err: Error = e as Error;
      const he: AtHttpError | null = err instanceof AtHttpError ? err as AtHttpError : null;
      this.failTokenVerify(err);
      this.toast(verifyToastFailText('token', he !== null ? he.status : 0, this.tokenVerifyErr));
    } finally {
      this.verifyingToken = false;
    }
  }

  private async doVerifyAdmin(): Promise<void> {
    if (this.connReadErr.length > 0 || this.verifyingAdmin) {
      return;
    }
    const user: string = this.adminUser.trim();
    let pass: string = this.adminPass;
    // 后端账密验证要求两项都有（无「空密码沿用已存」分支）；密码框留空时
    // 只有当已存密码存在才发 *** 占位（服务端替换为已存值）——
    // 否则占位符文案「留空保持不变」会变成一句谎话。
    if (user.length === 0) {
      this.adminVerifyErr = t($r('app.string.at_settings_admin_need_user'));
      this.toast(this.adminVerifyErr);
      return;
    }
    if (pass.trim().length === 0) {
      if (!this.adminPassStored) {
        this.adminVerifyErr = t($r('app.string.at_settings_admin_need_pass'));
        this.toast(this.adminVerifyErr);
        return;
      }
      pass = '***';
    }
    this.verifyingAdmin = true;
    this.adminVerifyRes = null;
    this.adminVerifyErr = '';
    try {
      this.adminVerifyRes = await verifyHigress(this.formConn(), user, pass, this.gatewayUrls());
      if (this.adminVerifyRes.ok) {
        // 验证通过才持久化：清空密码框 + 置已存标记（秘密不在界面逗留）
        this.adminPass = '';
        this.adminPassStored = true;
        this.toast(t($r('app.string.at_settings_verify_toast_ok_admin')));
      } else {
        this.adminVerifyErr =
          this.adminVerifyRes.error.length > 0 ? this.adminVerifyRes.error : this.adminVerifyRes.message;
        this.toast(verifyToastFailText('admin', 0, this.adminVerifyErr));
      }
    } catch (e) {
      const err: Error = e as Error;
      const he: AtHttpError | null = err instanceof AtHttpError ? err as AtHttpError : null;
      this.failAdminVerify(err);
      this.toast(verifyToastFailText('admin', he !== null ? he.status : 0, this.adminVerifyErr));
    } finally {
      this.verifyingAdmin = false;
    }
  }

  private async doLogin(): Promise<void> {
    if (this.connReadErr.length > 0 || this.loginBusy) {
      return;
    }
    // 后端 /login 要求账号密码都非空：任一为空就地拦（不白跑一次往返）
    if (this.loginUser.trim().length === 0 || this.loginPass.trim().length === 0) {
      this.loginMsg = t($r('app.string.at_settings_login_first'));
      this.loginMsgErr = true;
      return;
    }
    this.loginBusy = true;
    this.loginMsg = '';
    this.loginMsgErr = false;
    try {
      await matrixLogin(this.formConn(), this.loginUser, this.loginPass);
      this.loginPass = '';
      // 登录后解析自身身份（GET /api/v1/me，Bearer = 刚才拿到的 Matrix token）并持久化
      this.identityProbeStarted = true;
      const me: AtMyIdentity = await refreshMyIdentity();
      this.loginMsg = identityLoginTextOf(me);
      this.loginMsgErr = me.state !== 'ok';
      // 账号仓库：登录成功即入库（旧单账号首次登录自动成为第一个账号）；
      // 入库失败不翻转登录结果（下次保存/打开账号列表会自动补）。
      await this.upsertAccountFromDisk();
      // 登录写入必刷 rev → 显式动作恒回（表单脏也不跳过）；回填失败要显形
      const reread: boolean = await this.rereadDisk();
      if (!reread) {
        this.loginMsg = tf($r('app.string.at_settings_login_reread_fail'), this.rereadErrText());
        this.loginMsgErr = true;
      }
    } catch (e) {
      const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
      this.loginMsg = he !== null && he.detail.length > 0
        ? he.detail
        : describeAtError(connLabel(this.formConn()), e as Error);
      this.loginMsgErr = true;
    } finally {
      this.loginBusy = false;
    }
  }

  // 已登录用户打开本页时补一次身份解析（每页一次；重新打开页面/重新登录再试）
  private probeIdentityIfNeeded(): void {
    if (this.identityProbeStarted || this.conn === null ||
      this.conn.matrix.accessToken.trim().length === 0) {
      return;
    }
    this.identityProbeStarted = true;
    refreshMyIdentity().then((): void => {
      // 身份结果已由 refreshMyIdentity 持久化；登录态 UI 下次 reloadConn 自然读到
      // 账号仓库：老连接首次打开本页补探身份后顺手入库（身份缓存/级别 chip 同源）
      void this.upsertAccountFromDisk();
    }).catch((e: Error): void => {
      this.identityProbeStarted = false;
    });
  }

  // 账号仓库入库：读磁盘最新连接 → upsert；失败静默（账号仓库是派生便捷层，
  // 不因入库失败把登录/保存结果说成失败；下次保存或打开账号列表会自动补）。
  private async upsertAccountFromDisk(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
      const latest: AtConnection | null = await loadConnection(ctx);
      if (latest !== null) {
        await saveCurrentAccount(latest);
      }
    } catch (e) {
      // 静默：不阻断登录/保存主流程
    }
  }

  // 展开式分步诊断（行 key 集合：族前缀|地址）：整表重建换引用，使 @Prop expanded 可靠同步。
  private toggleDiag(key: string): void {
    const i: number = this.diagExpanded.indexOf(key);
    if (i >= 0) {
      const next: string[] = this.diagExpanded.slice();
      next.splice(i, 1);
      this.diagExpanded = next;
    } else {
      this.diagExpanded = this.diagExpanded.concat([key]);
    }
  }

  // 表单值仍由页面 @State 流经本 builder → SettingsFamilySection @Prop → AddrSlotView @Prop；
  // 错误文案与校验同源（slotIssueText），「点过保存后才展示行内校验」口径不变。
  @Builder
  familySection(fi: number) {
    SettingsFamilySection({
      fi: fi,
      url0: this.formSlots[fi * 2].url,
      type0: this.formSlots[fi * 2].type,
      user0: this.formSlots[fi * 2].user,
      secret0: this.formSlots[fi * 2].secret,
      stored0: this.formSlots[fi * 2].stored,
      err0: this.validateShown ? slotIssueText(this.formSlots, fi * 2) : '',
      hint0: this.slotDetectIndex === fi * 2 ? this.slotDetectHint : '',
      url1: this.formSlots[fi * 2 + 1].url,
      type1: this.formSlots[fi * 2 + 1].type,
      user1: this.formSlots[fi * 2 + 1].user,
      secret1: this.formSlots[fi * 2 + 1].secret,
      stored1: this.formSlots[fi * 2 + 1].stored,
      err1: this.validateShown ? slotIssueText(this.formSlots, fi * 2 + 1) : '',
      hint1: this.slotDetectIndex === fi * 2 + 1 ? this.slotDetectHint : '',
      sglangEnabled: this.sglangEnabled,
      validateShown: this.validateShown,
      saving: this.saving,
      onField: (index: number, field: string, value: string): void => {
        this.setSlotField(index, field, value);
      },
      onType: (index: number, type: string): void => {
        this.setAuthType(index, type);
      },
      onSglang: (on: boolean): void => {
        if (this.sglangEnabled === on) {
          return;
        }
        this.sglangEnabled = on;
        this.markDirty();
      },
      onUrlBlur: (index: number, value: string): void => {
        void this.detectSlotField(index, value);
      }
    })
  }

  @Builder
  customTitleBar() {
    Row() {
      Text(t($r('app.string.at_accounts_title')))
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

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          if (this.initialLoad && this.connReadErr.length === 0) {
            // 首帧：不渲染初始空表单（空表单可被误存成「清空配置」）
            SettingsLoadingCard()
          } else {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                // 配置文件损坏态横幅 + 读失败专卡（带导入恢复入口）迁「添加
                // 账号与服务器」页（pages/AccountAddPage.ets）页顶（导入导出属于该页）——conn 读失败（三态之一：磁盘有值但读失败 ≠ 从未保存）
                // = 简卡：重试 + 指针行到导入恢复页（键值已改指向新页）
                if (this.connReadErr.length > 0) {
                  Column({ space: 12 }) {
                    Text(t($r('app.string.at_settings_read_fail')))
                      .fontSize(UiTokens.fsSecondary)
                      .fontColor($r('app.color.status_error'))
                    Text(this.connReadErr)
                      .fontSize(UiTokens.fsCaption)
                      .fontColor($r('app.color.text_secondary'))
                      .textAlign(TextAlign.Center)
                    // 长条按钮统一组件（与卡片同宽 / 42·10 / 按压点光源+弹性反馈；内容区不挂材质）
                    LongActionButton({
                      label: t($r('app.string.common_retry')),
                      isDark: this.isDark,
                      inset: false,
                      marginTop: 0,
                      marginBottom: 0,
                      onTap: (): void => {
                        this.reloadConn(true);
                      }
                    })
                    // 指针行：导入恢复在「添加账号与服务器」页
                    Text(t($r('app.string.at_settings_read_fail_go_accounts')))
                      .fontSize(UiTokens.fsBody)
                      .fontColor(accentColor(this.isDark))
                      .textAlign(TextAlign.Center)
                      .onClick((): void => {
                        this.openAddAccountPage();
                      })
                  }
                  .width('100%')
                  // 错误态文案与长条按钮统一左右内缩 pageHMargin（按钮 inset=false，容器给统一内边距）
                  .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })
                  .justifyContent(FlexAlign.Center)
                }

                // ── 顶部段：当前账号卡 +「切换账号」按钮（打开 AccountCenter 窗口级对话框；
                //    原段①页内 AccountCenter 列表区移除——列表整体进对话框，
                //    对话框内「添加账号」行推 'accountadd' 独立整页）──
                Column() {
                  Text(t($r('app.string.at_accounts_title')))
                    .fontSize(UiTokens.fsBody)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary_strong'))
                    .width('100%')
                    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                    .margin({ top: 24 })
                  Text(this.accountSummary())
                    .fontSize(UiTokens.fsSecondary)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                    .margin({ top: 8 })
                    .wordBreak(WordBreak.BREAK_ALL)
                  LongActionButton({
                    label: t($r('app.string.at_accounts_switch_btn')),
                    isDark: this.isDark,
                    onTap: (): void => {
                      this.openAccountCenter();
                    }
                  })
                }
                .width('100%')

                // ── 段② 地址配置 + 登录/token/admin + 连通性测试 + 保存（后四块自「设置」页搬回）──
                Text(t($r('app.string.at_settings_addr_title')))
                  .fontSize(UiTokens.fsBody)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary_strong'))
                  .width('100%')
                  .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                  .margin({ top: 24 })
                if (this.conn !== null && this.cfg === null && !this.loading && this.cfgErr.length > 0) {
                  // 配置读取失败：段② 给占位卡 + 重试（不渲染空表单）
                  SettingsLoadFailCard({
                    isDark: this.isDark,
                    onRetry: (): void => {
                      this.cfgErr = '';
                      this.refreshConfig(true);
                    }
                  })
                } else if (this.initialLoad ||
                  (this.conn !== null && this.cfg === null && this.loading && !this.cfgLoaded)) {
                  // 首轮配置读取中：不渲染初始空表单
                  SettingsLoadingCard()
                } else {
                  // 「聊天页面」卡（插件 grid 首张通栏卡）：内/外网两条路径说明
                  SettingsPathsNote()
                  // 凭据记忆状态总览（插件「访问地址」卡头部 6 项；绿点=已保存 / 灰点=未保存）
                  SettingsCredOverview({
                    cfg: this.cfg,
                    tokenSource: this.tokenSource,
                    unified: this.entryMode === 'unified'
                  })

                  // 统一入口（统一入口部署下一个 base URL 同时承载
                  // controller API <entry>/api/v1/... 与 Matrix <entry>/_matrix/...；
                  // 派生规则）：开关打开 = 只填一个入口，保存时由服务层派生
                  // Controller / Matrix 两族地址；关闭 = 下方分地址高级填法（旧行为不变）。
                  // 统一入口打开时，
                  // 除本卡片的入口输入框 + 说明外，所有其它地址显示/输入都隐藏——分地址
                  // 两族 familySection(0)/(1) 不渲染（见下方 if）。
                  SettingsEntrySection({
                    entryMode: this.entryMode,
                    entryUrl: this.entryUrl,
                    entryUrlWan: this.entryUrlWan,
                    entryDetectHint: this.entryDetectHint,
                    entryDetectSlot: this.entryDetectSlot,
                    lanAuthType: this.entryAuthLan.type,
                    lanAuthUser: this.entryAuthLan.user,
                    lanAuthSecret: this.entryAuthLan.secret,
                    lanAuthStored: this.entryAuthLan.stored,
                    lanAuthErr: this.entryAuthErrOf(false),
                    wanAuthType: this.entryAuthWan.type,
                    wanAuthUser: this.entryAuthWan.user,
                    wanAuthSecret: this.entryAuthWan.secret,
                    wanAuthStored: this.entryAuthWan.stored,
                    wanAuthErr: this.entryAuthErrOf(true),
                    saving: this.saving,
                    onToggle: (on: boolean): void => {
                      this.onEntryToggle(on);
                    },
                    onUrl: (v: string): void => {
                      this.onEntryUrl(v);
                    },
                    onUrlWan: (v: string): void => {
                      this.onEntryUrlWan(v);
                    },
                    onUrlBlur: (slot: number, v: string): void => {
                      void this.detectEntryField(slot, v);
                    },
                    onLanAuthType: (type: string): void => {
                      this.pickEntryAuthType(0, type);
                    },
                    onLanAuthUser: (v: string): void => {
                      this.setEntryAuthField(0, 'user', v);
                    },
                    onLanAuthSecret: (v: string): void => {
                      this.setEntryAuthField(0, 'secret', v);
                    },
                    onWanAuthType: (type: string): void => {
                      this.pickEntryAuthType(1, type);
                    },
                    onWanAuthUser: (v: string): void => {
                      this.setEntryAuthField(1, 'user', v);
                    },
                    onWanAuthSecret: (v: string): void => {
                      this.setEntryAuthField(1, 'secret', v);
                    }
                  })

                  // 统一入口形态下：Controller / Matrix 由入口派生（不再单独编辑），Higress 走入口的
                  // Controller 网关 API（无需地址与管理员账密；旧 Console 路径仅在分地址高级保留）；
                  // SGLang 与入口无关，两档都保留。
                  if (this.entryMode !== 'unified') {
                    this.familySection(0)
                    this.familySection(1)
                    this.familySection(3)
                  }
                  this.familySection(2)

                  // 地址模式
                  SettingsAddressModeSection({
                    addressMode: this.addressMode,
                    onPick: (v: string): void => {
                      this.doQuickAddressMode(v);
                    }
                  })

                  // Matrix 登录 / Controller token / Higress admin 自「设置」页搬回
                  // （组件在 components/settings/SettingsAuthSections.ets）
                  SettingsLoginSection({
                    loginUser: this.loginUser,
                    loginPass: this.loginPass,
                    loggedInUser: this.cfg !== null ? this.cfg.matrixUserId : '',
                    loginMsg: this.loginMsg,
                    loginMsgErr: this.loginMsgErr,
                    loginBusy: this.loginBusy,
                    saving: this.saving,
                    isDark: this.isDark,
                    onUser: (v: string): void => {
                      if (v === this.loginUser) {
                        return;
                      }
                      this.loginUser = v;
                      this.loginMsg = '';
                      this.loginMsgErr = false;
                      this.markDirty();
                    },
                    onPass: (v: string): void => {
                      if (v === this.loginPass) {
                        return;
                      }
                      this.loginPass = v;
                      this.loginMsg = '';
                      this.loginMsgErr = false;
                      this.markDirty();
                    },
                    onLogin: (): void => {
                      this.doLogin();
                    }
                  })

                  // 旧凭据面（分地址高级专属；统一入口下不需要——登录只需 Matrix 账号密码，
                  // 模型网关经 Controller 网关 API 用 Matrix 身份）：Controller 管理员 token +
                  // Higress 管理员验证（旧 Console 路径）。统一入口形态下整体隐藏。
                  if (this.entryMode !== 'unified') {
                    // Controller 管理员 token
                    SettingsTokenSection({
                      ctrlToken: this.ctrlToken,
                      saving: this.saving,
                      tokenSource: this.tokenSource,
                      verifyingToken: this.verifyingToken,
                      tokenVerifyRes: this.tokenVerifyRes,
                      tokenVerifyErr: this.tokenVerifyErr,
                      isDark: this.isDark,
                      onToken: (v: string): void => {
                        if (v === this.ctrlToken) {
                          return;
                        }
                        this.ctrlToken = v;
                        this.tokenVerifyRes = null;
                        this.tokenVerifyErr = '';
                        this.markDirty();
                      },
                      onVerify: (): void => {
                        this.doVerifyToken();
                      }
                    })

                    // Higress 管理员验证
                    SettingsAdminSection({
                      adminUser: this.adminUser,
                      adminPass: this.adminPass,
                      adminPassStored: this.adminPassStored,
                      saving: this.saving,
                      verifyingAdmin: this.verifyingAdmin,
                      adminVerifyRes: this.adminVerifyRes,
                      adminVerifyErr: this.adminVerifyErr,
                      isDark: this.isDark,
                      onUser: (v: string): void => {
                        if (v === this.adminUser) {
                          return;
                        }
                        this.adminUser = v;
                        this.adminVerifyRes = null;
                        this.adminVerifyErr = '';
                        this.markDirty();
                      },
                      onPass: (v: string): void => {
                        if (v === this.adminPass) {
                          return;
                        }
                        this.adminPass = v;
                        this.adminVerifyRes = null;
                        this.adminVerifyErr = '';
                        this.markDirty();
                      },
                      onVerify: (): void => {
                        this.doVerifyAdmin();
                      }
                    })
                  }

                  // 连通性测试 + 结果（测表单草稿；语义自「设置」页搬回）
                  LongActionButton({
                    label: t($r('app.string.at_settings_test_btn')),
                    busyLabel: t($r('app.string.at_settings_test_testing')),
                    busy: this.testing,
                    isDark: this.isDark,
                    onTap: (): void => {
                      this.doTest();
                    }
                  })
                  // 插件：延迟提示与按钮同行；Harmony 按钮通栏，两行 hint 均落按钮下方
                  Text(t($r('app.string.at_settings_test_hint_latency')))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.text_tertiary'))
                    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                    .margin({ bottom: 2 })
                  Text(t($r('app.string.at_settings_test_hint_scheme')))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.text_tertiary'))
                    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                    .margin({ bottom: 10 })
                  if (this.testErr.length > 0) {
                    Text(this.testErr)
                      .fontSize(UiTokens.fsCaption)
                      .fontColor($r('app.color.status_error'))
                      .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                  }
                  SettingsTestResult({
                    testRes: this.testRes,
                    expanded: this.diagExpanded,
                    onToggleDiag: (key: string): void => {
                      this.toggleDiag(key);
                    }
                  })

                  // 保存（完整配置体：地址字段 + controller_token）
                  if (this.saveMsg.length > 0) {
                    Text(this.saveMsg)
                      .fontSize(UiTokens.fsCaption)
                      .fontColor(this.saveMsgErr ? $r('app.color.status_error') : $r('app.color.status_success'))
                      .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                      .margin({ bottom: 6 })
                      .wordBreak(WordBreak.BREAK_ALL)
                  }
                  LongActionButton({
                    label: this.cfg !== null && this.cfg.healthState === 'defaults-fallback'
                      ? t($r('app.string.at_settings_save_btn_fallback'))
                      : t($r('app.string.at_settings_save_btn')),
                    busyLabel: t($r('app.string.at_settings_saving')),
                    busy: this.saving,
                    isDark: this.isDark,
                    onTap: (): void => {
                      this.doSave();
                    }
                  })
                  // 导出配置（含凭据）+ 落盘状态（+ 自持导出弹窗）（导出 = 当前已配置部署的快照，
                  // 属当前账号域；添加页还没填无可导出）→ 宿主 = 本页，渲染于保存钮之后
                  //（原口径「配置数据管理挨着保存入口」）；connOf = 本页已保存 conn 口径
                  //（formConn()：conn!==null 返回真实连接，未保存兜底 emptyConnection）；
                  // 导入入口归「添加账号与服务器」页 SettingsImportEntry（添加表单之前）
                  SettingsExportSection({
                    isDark: this.isDark,
                    wide: this.pageW >= BP_LG,
                    cfg: this.cfg,
                    connOf: (): AtConnection => this.formConn()
                  })
                }

                // ── 段③ 自检（原二级页 pages/SelfcheckPage.ets 去壳为页内区；再收进
                // 窗口级对话框——标题行 + 统一规格「运行自检」按钮打开 SelfcheckDialog，
                // 内容 = 原 SelfcheckSection 原样，聊天布局诊断卡已删）──
                Text(t($r('app.string.at_selfcheck_title')))
                  .fontSize(UiTokens.fsBody)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary_strong'))
                  .width('100%')
                  .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
                  .margin({ top: 24 })
                LongActionButton({
                  label: t($r('app.string.at_selfcheck_run_btn')),
                  isDark: this.isDark,
                  onTap: (): void => {
                    this.openSelfcheck();
                  }
                })
              }
              .width('100%')
              // 顶部不留白（106 占位是首项）；底部留手势条 inset
              .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
          }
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
