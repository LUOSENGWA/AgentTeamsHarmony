/*
 * 技能中心（二级页）—— 1:1 对齐 Web components/SkillCenter.tsx：
 * 三节纵向排布 = ① 技能上传卡 + ② Worker 技能分配矩阵 + ③ MCP Servers；
 * 插件无分段/搜索/轮询，App 同步删除）。
 * 拆分：上传入口卡 → SkillsCatalogCard；分配矩阵 → SkillsMatrixCard（导出 WorkerRowState）；
 *   MCP 面板（含编辑半模态）→ SkillsMcpPanel；详情半模态 → SkillsDetailSheet；
 *   上传/新建半模态 → SkillsUploadSheet。
 * 本壳保留：取数/SWR 数据层、写前读门（#1477，展开懒拉 /workers/{name}）、
 *   行态写路径（replaceRow 整表换引用）、上传/详情 sheet 开关、技能包下载态、
 *   headerRow 与 build 骨架接线；子组件动作一律经回调回壳。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { uiMaterial } from '@kit.ArkUI';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { menuOptions } from '../theme/MenuMaterial';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { AtConnection, connLabel, loadConnectionSafe } from '../services/ConnectionStore';
import { storageAcctOf } from '../services/AccountScope';
import { describeAtError, fetchAuthStatus } from '../services/ConnectionService';
import {
  TeamInfo, McpServerInfo, SkillCatalogItem, WorkerUpdatePayload, TeamMutResult,
  fetchTeamAdmin, fetchSkillCatalog, updateWorker, fetchWorkerAssignedSkills, fetchWorkerMcpServers
} from '../services/AtTeam';
import { SwrBlob, swrKey, mergeById, pruneById } from '../services/local/AtSwr';
import { objOf, strOf, strArrOf } from '../services/JsonUtil';
import {
  WorkerRuntimeSkill, fetchWorkerSkills, setWorkerSkillPreload, updateWorkerMcp,
  downloadSkillZip, mergeSkillList, mergeMcpList
} from '../services/AtSkills';
import { saveCachedFileWithPicker } from '../services/MediaActions';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { showToast } from '../components/PromptUtil';
import { SkillsCatalogCard } from '../components/skills/SkillsCatalogCard';
import { SkillsMatrixCard, WorkerRowState } from '../components/skills/SkillsMatrixCard';
import { SkillsMcpPanel } from '../components/skills/SkillsMcpPanel';
import { SkillsDetailSheet } from '../components/skills/SkillsDetailSheet';
import { SkillsUploadSheet } from '../components/skills/SkillsUploadSheet';
import { hostContext } from '../services/HostContext';

@Builder
export function SkillsPageBuilder(_name: string, param: Object) {
  SkillsPage({ params: param })
}

@Component
export struct SkillsPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;
  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State rows: WorkerRowState[] = [];
  @State teams: TeamInfo[] = [];
  @State workersLoading: boolean = false;
  @State workersError: string = '';
  @State skillsRefreshing: boolean = false;   // 下拉刷新（Refresh $$ 双向绑定）
  @State catalog: SkillCatalogItem[] = [];
  // L2 视角团队选择
  @State l2Team: string = '';
  @State busyKeys: string[] = [];
  @State savingRow: string = '';
  // 技能包下载态（Web skillDlState：按「作用域×技能名」键控；404/405 → gone 隐藏）
  @State dlBusy: string[] = [];
  @State dlGone: string[] = [];
  // 上传 / 新建技能面板（表单态在 SkillsUploadSheet 内聚；本壳只持开关与初始值）
  @State upMode: string = 'zip'; // zip | new
  @State upTeam: string = '';
  private upGate: SheetGate = new SheetGate('skills.upload');
  // 上传 / 详情改窗口级对话框：节点绑定的半模态在 NavDestination 子树内会被框架立即关闭；
  // gate 实例保留仅作日志标签；对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  private upDialogId: number = -1;
  private detailDialogId: number = -1;
  // 技能详情半模态（Web SkillCenter「详情」弹窗同口径：来源 / 版本 / 运行时 / 渠道 / 描述 / 使用方）
  @State detailSkill: WorkerRuntimeSkill | null = null;
  @State detailCatalog: SkillCatalogItem | null = null;
  private detailGate: SheetGate = new SheetGate('skills.detail');
  private swr: SwrBlob = new SwrBlob();
  private catSub: string = '';   // 目录缓存所属 scope（team 切换时防串显）
  private storeListener: Callback<emitter.EventData> = (): void => { void this.reload(); };
  private themeListener: ThemeListener | null = null;
  private onPageArea = (_old: Area, now: Area): void => { this.pageW = areaWidthOf(now, this.pageW); };

  private onAppColorMode(): void {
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
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }
  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.workersLoading = this.conn !== null;
    await this.loadAll(false);
  }

  // ---------- 取数 ----------
  private async loadAll(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.workersLoading = false;
      return true;
    }
    // 身份：controller token 就绪 = L1；只有 Matrix token = L2（Web hasCtlToken 口径）
    try {
      this.hasToken = (await fetchAuthStatus(c)).controller_token !== 'none';
    } catch (e) {
      this.hasToken = false;
    }
    // Worker/团队列表（L2 走 Matrix 鉴权，服务端按可见范围过滤；humans/managers 失败静默）
    let ok: boolean = true;
    try {
      const admin = await fetchTeamAdmin(c);
      const out: WorkerRowState[] = [];
      for (const w of admin.workers) {
        const r: WorkerRowState = new WorkerRowState();
        r.name = w.name;
        r.team = w.team;
        r.role = w.role.length > 0 ? w.role : 'worker';
        r.runtime = w.runtime;
        r.skills = w.skills.slice();
        r.base = w.skills.slice();
        r.mcp = w.mcpServers;
        // 数据重取：保留已拉取的物化层/写前读层；detail ready 的行以详情为
        // 正源（列表投影可能不含 skills，回写列表值会清空已读配置）
        const old: WorkerRowState | null = this.rowOf(r.name);
        if (old !== null) {
          r.rtState = old.rtState;
          r.rtError = old.rtError;
          r.rtSkills = old.rtSkills;
          r.detailState = old.detailState;
          r.detailError = old.detailError;
          r.mcpState = old.mcpState;
          if (old.detailState === 'ok') {
            r.skills = old.skills.slice();
            r.base = old.base.slice();
          }
          if (old.mcpState === 'ok') {
            r.mcp = old.mcp;
          }
        }
        out.push(r);
      }
      this.rows = out;
      this.teams = admin.teams;
      this.workersError = '';
      // L2 团队选择（Web loadWorkers 同口径）：单团队自动选中；
      // 多团队保留仍有效的选择，失效（团队被删）/未选时回落首团队
      if (this.isL2()) {
        let valid: boolean = false;
        for (const tm of this.teams) {
          if (tm.name === this.l2Team) {
            valid = true;
            break;
          }
        }
        if (this.teams.length === 1 || !valid) {
          this.l2Team = this.teams.length > 0 ? this.teams[0].name : '';
        }
      }
    } catch (e) {
      ok = false;
      if (!silent) {
        this.workersError = tf($r('app.string.at_skills_workers_fail'),
          describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e))));
        this.toast(this.workersError);
      }
    }
    this.workersLoading = false;
    await this.loadCatalog(silent);
    return ok;
  }

  // 技能目录（L2 必带 ?team=；404 = 版本门 / 跨团队反探测）。
  // 目录仅作矩阵列与来源/详情的数据源：Web 端已删只读目录卡，加载失败不弹错。
  // SWR：目录空（首次/切团队）先出本地缓存不闪 loading；全量到手 mergeById 增量 + pruneById 减量。
  private async loadCatalog(silent: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    if (this.isL2() && this.l2Team.length === 0) {
      return;
    }
    const acct: string = storageAcctOf(c);
    const team: string = this.isL2() ? this.l2Team : '';
    const sub: string = this.isL2() ? this.l2Team : '';
    const dk: string = swrKey(['skills', acct, sub]);
    // 团队切换：scope 变了先清目录，避免上一团队目录串显
    if (sub !== this.catSub) {
      this.catalog = [];
      this.catSub = sub;
    }
    // SWR seed：目录空先出本地缓存
    if (this.catalog.length === 0) {
      const e = await this.swr.load('skills', acct, sub);
      if (e !== null) {
        const got: SkillCatalogItem[] = this.catalogFromJson(e.s);
        if (got.length > 0) {
          this.catalog = got;
        }
      }
    }
    if (!this.swr.beginDedupe(dk)) {
      return;
    }
    try {
      const items: SkillCatalogItem[] = await fetchSkillCatalog(c, team);
      this.catalog = this.mergeCatalog(items);
      await this.swr.save('skills', acct, sub, JSON.stringify(items));
      this.swr.resetBackoff(dk);
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('HTTP 404') >= 0) {
        this.catalog = [];
        await this.swr.clear('skills', acct, [sub]);
      }
      // 其余失败：矩阵降级为「已分配并集」，不打断其余两节（与 Web catalogNote 不渲染同口径）
    } finally {
      this.swr.endDedupe(dk);
    }
  }

  // 目录为权威全量：mergeById 增量（保序原位更新 / 追加）+ pruneById 减量（移除服务端已删项）
  private mergeCatalog(next: SkillCatalogItem[]): SkillCatalogItem[] {
    const idOf = (it: SkillCatalogItem): string => it.name;
    const merged: SkillCatalogItem[] = mergeById(this.catalog, next, idOf);
    const present: string[] = [];
    for (const it of next) {
      present.push(it.name);
    }
    return pruneById(merged, present, idOf);
  }
  // 目录 JSON → SkillCatalogItem[]（JsonUtil 口径；缺省/解析失败/无名 = 跳过）
  private catalogFromJson(s: string): SkillCatalogItem[] {
    const out: SkillCatalogItem[] = [];
    try {
      const arr: Object = JSON.parse(s) as Object;
      if (!Array.isArray(arr)) {
        return out;
      }
      for (const it of arr as Object[]) {
        const rec: Record<string, Object> | null = objOf(it);
        if (rec === null) {
          continue;
        }
        const item: SkillCatalogItem = new SkillCatalogItem();
        item.name = strOf(rec, 'name', '');
        item.description = strOf(rec, 'description', '');
        item.source = strOf(rec, 'source', '');
        item.agents = strArrOf(rec, 'agents');
        item.runtimes = strArrOf(rec, 'runtimes');
        item.version = strOf(rec, 'version', '');
        if (item.name.length === 0) {
          continue;
        }
        out.push(item);
      }
    } catch (e) {
      return [];
    }
    return out;
  }

  // ---------- 身份与行辅助 ----------
  private isL2(): boolean {
    return !this.hasToken;
  }
  private rowOf(name: string): WorkerRowState | null {
    for (const r of this.rows) {
      if (r.name === name) {
        return r;
      }
    }
    return null;
  }
  // 整表换引用刷新（逐项改字段不触发 @State 刷新）
  private replaceRow(name: string, fn: (r: WorkerRowState) => void): void {
    const out: WorkerRowState[] = [];
    for (const r of this.rows) {
      if (r.name === name) {
        fn(r);
      }
      out.push(r);
    }
    this.rows = out;
  }
  private catalogOf(name: string): SkillCatalogItem | null {
    for (const s of this.catalog) {
      if (s.name === name) {
        return s;
      }
    }
    return null;
  }

  // ---------- 写前读门（#1477） ----------
  // 展开时懒拉 GET /workers/{name}（分配层正源）；失败置 error，写控件由门阻断。
  private async ensureDetail(name: string): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    const r: WorkerRowState | null = this.rowOf(name);
    if (c === null || r === null) {
      return false;
    }
    if (r.detailState === 'ok') {
      return true;
    }
    this.replaceRow(name, (x: WorkerRowState): void => {
      x.detailState = 'loading';
      x.detailError = '';
    });
    try {
      const list: string[] = await fetchWorkerAssignedSkills(c, name);
      this.replaceRow(name, (x: WorkerRowState): void => {
        x.skills = list.slice();
        x.base = list.slice();
        x.detailState = 'ok';
        x.detailError = '';
      });
      return true;
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      this.replaceRow(name, (x: WorkerRowState): void => {
        x.detailState = 'error';
        x.detailError = `${t($r('app.string.at_skills_detail_fail'))}：${msg}`;
      });
      this.toast(`${t($r('app.string.at_skills_detail_fail'))}：${msg}`);
      return false;
    }
  }

  // MCP 编辑前读（同端点；已读过的行直接用壳内缓存，避免重复请求）
  private async loadMcpForEdit(name: string): Promise<McpServerInfo[] | null> {
    const c: AtConnection | null = this.conn;
    const r: WorkerRowState | null = this.rowOf(name);
    if (c === null || r === null) {
      return null;
    }
    if (r.mcpState === 'ok') {
      return r.mcp;
    }
    try {
      const list: McpServerInfo[] = await fetchWorkerMcpServers(c, name);
      this.replaceRow(name, (x: WorkerRowState): void => {
        x.mcp = list;
        x.mcpState = 'ok';
      });
      return list;
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      this.toast(`${t($r('app.string.at_skills_detail_fail'))}：${msg}`);
      return null;
    }
  }

  // ---------- ② 矩阵动作 ----------
  // 展开：分配层写前读 + 物化层懒加载并行（物化层 404/403 只影响该块）
  private async expandFetch(name: string): Promise<void> {
    void this.ensureDetail(name);
    await this.loadRuntime(name);
  }

  private async loadRuntime(name: string): Promise<void> {
    const r: WorkerRowState | null = this.rowOf(name);
    const c: AtConnection | null = this.conn;
    if (r === null || c === null || r.rtState.length > 0) {
      return;
    }
    this.replaceRow(name, (x: WorkerRowState): void => {
      x.rtState = 'loading';
      x.rtError = '';
    });
    const result = await fetchWorkerSkills(c, name);
    if (this.rowOf(name) === null) {
      return;
    }
    this.replaceRow(name, (x: WorkerRowState): void => {
      if (result.off) {
        x.rtState = 'error';
        x.rtError = t($r('app.string.at_skills_runtime_unavailable'));
      } else if (result.error.length > 0) {
        x.rtState = 'error';
        x.rtError = result.error;
      } else {
        x.rtState = 'ok';
        x.rtSkills = result.skills;
      }
    });
  }

  private detailGateText(state: string, forSave: boolean): string {
    if (state === 'error') {
      return t(forSave ? $r('app.string.at_skills_detail_fail_save')
        : $r('app.string.at_skills_detail_fail_ro'));
    }
    return t($r('app.string.at_skills_detail_loading_warn'));
  }

  private toggleGridSkill(worker: string, skill: string): void {
    const r: WorkerRowState | null = this.rowOf(worker);
    if (r === null) {
      return;
    }
    if (r.detailState !== 'ok') {
      this.toast(this.detailGateText(r.detailState, false));
      return;
    }
    const next: string[] = [];
    let had: boolean = false;
    for (const s of r.skills) {
      if (s === skill) {
        had = true;
        continue;
      }
      next.push(s);
    }
    if (!had) {
      next.push(skill);
    }
    this.replaceRow(worker, (x: WorkerRowState): void => {
      x.skills = next;
    });
  }

  private resetRow(worker: string): void {
    this.replaceRow(worker, (x: WorkerRowState): void => {
      x.skills = x.base.slice();
    });
  }
  private async saveRow(worker: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const r: WorkerRowState | null = this.rowOf(worker);
    if (c === null || r === null || this.savingRow.length > 0) {
      return;
    }
    if (r.detailState !== 'ok') {
      this.toast(this.detailGateText(r.detailState, true));
      return;
    }
    this.savingRow = worker;
    // 保留值契约（1:1 插件 mergeSkillList）：PUT 整字段替换 → 提交 merge(存量, 编辑)，
    // 用户未触碰的存量项不丢
    const next: string[] = mergeSkillList(r.base, r.skills);
    const p: WorkerUpdatePayload = new WorkerUpdatePayload();
    p.skills = next;
    p.hasSkills = true;
    try {
      const res: TeamMutResult = await updateWorker(c, worker, p);
      if (!res.ok) {
        if (res.failText.indexOf('HTTP 403') >= 0) {
          this.toast(t($r('app.string.at_skills_saved_403')));
        } else {
          this.toast(res.failText);
        }
        return;
      }
      // 1:1 插件 saveWorkerSkills：成功基线 = 实际写入的合并列表（非编辑列表）——
      // 用户取消勾选的存量项仍在 next 中 → 行保持 dirty 至「重置」（插件契约副作用）
      this.replaceRow(worker, (x: WorkerRowState): void => {
        x.base = next;
      });
      this.toast(tf($r('app.string.at_skills_saved'), worker));
    } catch (e) {
      this.toast(describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e))));
    } finally {
      this.savingRow = '';
    }
  }

  private async togglePreload(worker: string, skill: string, next: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const key: string = `${worker}::${skill}`;
    if (this.busyKeys.indexOf(key) >= 0) {
      return;
    }
    const busy: string[] = this.busyKeys.slice();
    busy.push(key);
    this.busyKeys = busy;
    try {
      await setWorkerSkillPreload(c, worker, skill, next);
      this.replaceRow(worker, (x: WorkerRowState): void => {
        const list: WorkerRuntimeSkill[] = [];
        for (const s of x.rtSkills) {
          if (s.name === skill) {
            s.preload = next;
            s.enabled = true;
          }
          list.push(s);
        }
        x.rtSkills = list;
      });
      this.toast(next ? tf($r('app.string.at_skills_preload_on'), skill)
        : tf($r('app.string.at_skills_preload_off'), skill));
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('HTTP 403') >= 0) {
        this.toast(t($r('app.string.at_skills_preload_403')));
      } else if (msg.indexOf('HTTP 404') >= 0) {
        this.toast(t($r('app.string.at_skills_preload_404')));
      } else if (msg.indexOf('HTTP 502') >= 0) {
        this.toast(t($r('app.string.at_skills_preload_502')));
      } else {
        this.toast(msg);
      }
    } finally {
      const rest: string[] = [];
      for (const k of this.busyKeys) {
        if (k !== key) {
          rest.push(k);
        }
      }
      this.busyKeys = rest;
    }
  }

  // ---------- ③ MCP ----------
  // MCP 保存的数据侧：写目录 + 行态回写；true = 成功（面板关 sheet + toast），false = 失败留面板
  private async onMcpSave(name: string, clean: McpServerInfo[]): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    const r: WorkerRowState | null = this.rowOf(name);
    if (c === null || r === null) {
      return false;
    }
    try {
      // 保留值契约（1:1 插件 mergeMcpList）：PUT 整字段替换 → 按 name 合并
      // （existing 序保留 / 同名 edited 覆盖 / 新增追加）——存量 MCP 不丢
      const next: McpServerInfo[] = mergeMcpList(r.mcp, clean);
      await updateWorkerMcp(c, name, next);
      this.replaceRow(name, (x: WorkerRowState): void => {
        x.mcp = next;
        x.mcpState = 'ok';
      });
      return true;
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('HTTP 403') >= 0) {
        this.toast(t($r('app.string.at_skills_mcp_403')));
      } else {
        this.toast(msg);
      }
      return false;
    }
  }

  // ---------- 详情半模态 ----------
  private openDetailSheet(s: WorkerRuntimeSkill): void {
    this.detailSkill = s;
    this.detailCatalog = null;
    this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.detailGate, this.pageW >= BP_LG, (): void => { this.detailSheetBuilder() })
    ).then((id: number): void => {
      this.detailDialogId = id;
      SheetDiag.log('dlg-opened', `${this.detailGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.detailGate.label);
    });
  }
  // 分配矩阵格「详情」（Web：catalogByName 命中才弹，未命中为 no-op）
  private openCatalogDetailOf(name: string): void {
    const c: SkillCatalogItem | null = this.catalogOf(name);
    if (c === null) {
      return;
    }
    this.detailSkill = null;
    this.detailCatalog = c;
    this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.detailGate, this.pageW >= BP_LG, (): void => { this.detailSheetBuilder() })
    ).then((id: number): void => {
      this.detailDialogId = id;
      SheetDiag.log('dlg-opened', `${this.detailGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.detailGate.label);
    });
  }

  // ---------- ① 上传 / 新建 / 下载 ----------
  // 上传目标团队候选：L1 = worker 团队去重排序（Web teamChoices 同口径）；L2 = 可见团队
  private uploadTeams(): string[] {
    if (this.isL2()) {
      const out: string[] = [];
      for (const tm of this.teams) {
        out.push(tm.name);
      }
      return out;
    }
    const seen: Record<string, boolean> = {};
    const out: string[] = [];
    for (const r of this.rows) {
      if (r.team.length > 0 && seen[r.team] === undefined) {
        seen[r.team] = true;
        out.push(r.team);
      }
    }
    out.sort((a: string, b: string): number => a.localeCompare(b));
    return out;
  }

  private openUpload(mode: string): void {
    this.upMode = mode;
    const choices: string[] = this.uploadTeams();
    let init: string = this.isL2() ? this.l2Team : '';
    if (init.length === 0 || choices.indexOf(init) < 0) {
      init = choices.length > 0 ? choices[0] : '';
    }
    this.upTeam = init;
    this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.upGate, this.pageW >= BP_LG, (): void => { this.uploadSheetBuilder() })
    ).then((id: number): void => {
      this.upDialogId = id;
      SheetDiag.log('dlg-opened', `${this.upGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.upGate.label);
    });
  }

  private dlScope(): string {
    return this.isL2() ? this.l2Team : '';
  }
  private dlKey(name: string): string {
    return `${this.dlScope()}::${name}`;
  }
  // Web skillDlState：gone 隐藏按钮，busy 防重复点击
  private skillDlState(name: string): string {
    const key: string = this.dlKey(name);
    if (this.dlGone.indexOf(key) >= 0) {
      return 'gone';
    }
    if (this.dlBusy.indexOf(key) >= 0) {
      return 'busy';
    }
    return 'ready';
  }

  private async downloadCatalog(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const key: string = this.dlKey(name);
    if (this.dlGone.indexOf(key) >= 0 || this.dlBusy.indexOf(key) >= 0) {
      return;
    }
    const busy: string[] = this.dlBusy.slice();
    busy.push(key);
    this.dlBusy = busy;
    try {
      const team: string = this.dlScope();
      const bytes: Uint8Array = await downloadSkillZip(c, name, team);
      const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
      const dest: string = `${ctx.cacheDir}/${name}.zip`;
      const out: fs.File = fs.openSync(dest,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(out.fd, bytes.buffer);
      } finally {
        fs.closeSync(out);
      }
      await saveCachedFileWithPicker(ctx, dest, `${name}.zip`);
      this.toast(tf($r('app.string.at_skills_download_start'), name));
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('HTTP 404') >= 0 || msg.indexOf('HTTP 405') >= 0) {
        // builtin 无存储包 / 老控制器无路由 / 越权隐藏 → 隐藏该操作（能力降级，不报错）
        const gone: string[] = this.dlGone.slice();
        gone.push(key);
        this.dlGone = gone;
      } else {
        this.toast(tf($r('app.string.at_skills_download_fail'), msg));
      }
    } finally {
      const rest: string[] = [];
      for (const k of this.dlBusy) {
        if (k !== key) {
          rest.push(k);
        }
      }
      this.dlBusy = rest;
    }
  }

  // L2 团队选项（bindMenu）
  private teamMenuItems(): MenuElement[] {
    const out: MenuElement[] = [];
    const list: TeamInfo[] = this.teams;
    for (const tm of list) {
      out.push({
        value: tm.name,
        action: (): void => { this.l2Team = tm.name; void this.loadCatalog(true); }
      });
    }
    return out;
  }

  // ---------- 视图 ----------
  @Builder
  headerRow() {
    Column() {
      Row() {
        Column() {
          Text(this.isL2() ? t($r('app.string.at_skills_l2_info')) : t($r('app.string.at_skills_l1_info')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row() {
            if (this.workersLoading) {
              LoadingProgress()
                .width(16)
                .height(16)
                .color($r('app.color.text_secondary'))
                .margin({ right: 4 })
            }
            Text(t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_primary_strong'))
          }
          .alignItems(VerticalAlign.Center)
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 10 })
        .onClick((): void => {
          void this.loadAll(false);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      // 单团队自动选中（loadAll 内完成）→ 选择器仅多团队时渲染（Web l2Teams.length > 1 同口径）
      if (this.isL2() && this.teams.length > 1) {
        // 团队选择器：bindMenu 消费点击，Row 壳只承载形态（无选中语义，不做按钮）
        Row() {
          Text(t($r('app.string.at_skills_team')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          Text(this.l2Team.length > 0 ? this.l2Team : t($r('app.string.at_skills_team_placeholder')))
            .fontSize(UiTokens.fsChip)
            .fontColor(this.l2Team.length > 0
              ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 160 })
          Image($r('app.media.chevron_down'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_tertiary'))
        }
        .height(28)
        .padding({ left: 12, right: 8 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ top: 10 })
        .bindMenu(this.teamMenuItems(), menuOptions())
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // ---------- 半模态 builders（薄组件包装；开关/门在本壳） ----------
  @Builder
  uploadSheetBuilder() {
    SkillsUploadSheet({
      mode: this.upMode,
      teamInit: this.upTeam,
      conn: this.conn,
      teamChoices: this.uploadTeams(),
      isDark: this.isDark,
      onClose: (): void => {
        if (this.upDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.upDialogId);
          this.upDialogId = -1;
        }
      },
      onUploaded: (): void => { void this.loadAll(true); }
    })
  }

  @Builder
  detailSheetBuilder() {
    SkillsDetailSheet({
      skill: this.detailSkill,
      catalog: this.detailCatalog
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_skills_title')))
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
          Refresh({ refreshing: $$this.skillsRefreshing }) {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、可滚到标题栏之下（平台 GRADIENT_BLUR 罩住）；
                // 首占位 = 栏体 106（无工具条；token 158 = 106 + 52 搜索条）
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryStripTopInset - 52)
                this.headerRow()
                if (this.conn === null) {
                  Text(t($r('app.string.at_settings_no_conn')))
                    .fontSize(UiTokens.fsSecondary)
                    .fontColor($r('app.color.text_tertiary'))
                    .width('100%')
                    .textAlign(TextAlign.Center)
                    .padding({ top: 48 })
                } else {
                  // ① 技能上传（只读目录卡已删）
                  SkillsCatalogCard({
                    isDark: this.isDark,
                    onOpenUpload: (mode: string): void => { this.openUpload(mode); }
                  })
                  // ② Worker 技能分配矩阵
                  SkillsMatrixCard({
                    rows: this.rows,
                    catalog: this.catalog,
                    isL2: this.isL2(),
                    isDark: this.isDark,
                    pageW: this.pageW,
                    workersLoading: this.workersLoading,
                    workersError: this.workersError,
                    savingRow: this.savingRow,
                    busyKeys: this.busyKeys,
                    onExpand: (name: string): void => { void this.expandFetch(name); },
                    onRetryDetail: (name: string): void => { void this.ensureDetail(name); },
                    onOpenDetail: (s: WorkerRuntimeSkill): void => { this.openDetailSheet(s); },
                    onOpenCatalogDetail: (name: string): void => { this.openCatalogDetailOf(name); },
                    onToggleGridSkill: (worker: string, skill: string): void => { this.toggleGridSkill(worker, skill); },
                    onResetRow: (worker: string): void => { this.resetRow(worker); },
                    onSaveRow: (worker: string): void => { void this.saveRow(worker); },
                    onTogglePreload: (worker: string, skill: string, next: boolean): void => {
                      void this.togglePreload(worker, skill, next);
                    },
                    dlState: (name: string): string => this.skillDlState(name),
                    onDownload: (name: string): void => { void this.downloadCatalog(name); }
                  })
                  // ③ MCP Servers
                  SkillsMcpPanel({
                    rows: this.rows,
                    isL2: this.isL2(),
                    isDark: this.isDark,
                    loading: this.workersLoading,
                    pageW: this.pageW,
                    onLoadMcp: (name: string): Promise<McpServerInfo[] | null> => this.loadMcpForEdit(name),
                    onMcpSaved: (name: string, clean: McpServerInfo[]): Promise<boolean> => {
                      return this.onMcpSave(name, clean);
                    }
                  })
                }
              }
              .width('100%')
              .constraintSize({ minHeight: '100%' })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          }
          .width('100%')
          .height('100%')
          .onRefreshing((): void => {
            void this.reload().then((): void => {
              this.skillsRefreshing = false;
            }).catch((): void => {
              this.skillsRefreshing = false;
            });
          })
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        // 顶部不留白：内容从 y=0 起、滚到标题栏之下（106 占位是 Scroll 内首项，见上）；
        // 底部只留手势条 inset（二级页不用 bottomInset —— 那是根页悬浮 tab 栏的让位）
        .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 0, bottom: UiTokens.secondaryEndInset })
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
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
