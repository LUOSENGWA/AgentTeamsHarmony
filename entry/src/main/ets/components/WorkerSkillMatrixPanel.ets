/*
 * WorkerSkillMatrixPanel.ets —— per-Worker 技能矩阵折叠面板（Web
 * components/SkillCenter.tsx onlyWorker 嵌入版移植，参照源只读：双层矩阵
 * 状态机 L120-165 / saveMatrix 整字段替换 L440-450 / preload 语义 L158-170）。
 * Web 版是多 Worker 矩阵卡，本版为 App A workerDetail 区单 Worker 上下文。
 *
 * 双层展示（关键行为；两层可背离，必须都显）：
 * - 分配层（「管理员声明给了什么」）= WorkerInfo.skills（spec.skills，CRD
 *   显式分配）；读 = GET /workers/{name}（AtTeam.fetchWorkerRecord，返回完整
 *   WorkerInfo：skills + 技能热重载能力位；与 fetchWorkerMcpServers 同端点
 *   同解析）；写 = PUT /workers/{name}
 *   {skills:[...]} 整字段替换（updateWorker hasSkills=true，空数组=全清；
 *   Web saveWorkerSkills 同款语义）。
 * - 物化层（「实际能调用什么」）= GET /workers/{name}/skills
 *   （AtSkills.fetchWorkerSkills → WorkerSkillsResult 三态：off=404 版本门
 *   / error=其他失败 / skills=已加载）。materialize-at-assign（#1238）/
 *   builtin/镜像自带技能不写 spec.skills → 分配层空但物化层非空 = 「物化
 *   未声明但可正常调用」。
 * - 目录（编辑候选）= GET /skills[?team=]（AtTeam.fetchSkillCatalog；
 *   L2 必须带 ?team=，cross-team → 404）。
 * 数据层全部复用 services/AtSkills.ets + services/AtTeam.ets 既有端点
 * （不重造；分配层与技能热重载能力位共用同一次 GET /workers/{name} 的
 * fetchWorkerRecord，AtSkills 尾部纯函数）。
 *
 * preload 开关（物化层 per-skill 可写面）：
 * - PUT /workers/{n}/skills/{s}/preload（AtSkills.setWorkerSkillPreload）；
 *   preload=true = 技能全文常驻该 worker 每 session system prompt（QwenPaw
 *   2.2.1+ always-on，有 per-session token 成本）。
 * - 写权限最终服务端判定（前端不写死角色）：L1 任意 worker；
 *   L2 human 限自己团队；team leader 只读 → 403。
 * - 乐观更新 + 失败回滚 + 确认后才给内联提示（不做乐观 toast——Web toast
 *   后置同口径，仓内 setMsg 一致）；403 → 该行开关转只读（禁用）；
 *   404 → 隐藏该行开关（版本门/无此技能）；502 → worker 不可达提示。
 *
 * 能力行（上游 #1829「技能热重载」）：
 * - WorkerInfo.skillHotReload 随分配层同一次 GET /workers/{name} 读出；
 *   skillHotReloadSet 仅显式 boolean 才算声明（仿 containerManagedSet 口径：
 *   上游 omitempty 使 false 通常不下发，缺省 = 未声明，不等于「不支持」）。
 * - 仅已声明时渲染「技能热重载：支持/不支持」行；未声明（老控制器/列表投影）
 *   完全不渲染 → 老控制器面板节点与改造前一致（零变化）。
 *
 * 交互口径（段头家族，WorkerMcpPanel/WorkerToolsPanel 同款）：
 * - 惰性加载：默认收起，首次展开才发两个 GET（分配层 + 物化层，N+1 只在
 *   展开时）；加载一次后折叠/展开不重拉（Web loadedRef 同款）；刷新按钮
 *   手动重置两路。
 * - 两层独立加载：一层失败不阻塞另一层（版本门只压物化层，分配层照常显）。
 * - 分配层编辑（l1）：候选 = 已分配 ∪ 目录（Web skillColumns 同款并集，
 *   防整字段替换丢失未列目录项）勾选 + 手工补录未列名称（校验复用
 *   AtSkills.isValidSkillName）；保存 = 选中集整字段替换。
 * - 单 Worker 上下文：定显 worker 名，无选择器。
 *
 * @Component 口径：有编辑态（@State assigned/matSkills/draft 等）→ struct
 * 合法（WorkerMcpPanel 同款；无状态子展示才用 LlmTuningFields 的顶层
 * @Builder 形态）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  SkillCatalogItem, WorkerInfo, WorkerUpdatePayload,
  fetchSkillCatalog, fetchWorkerRecord, updateWorker
} from '../services/AtTeam';
import {
  WorkerRuntimeSkill, WorkerSkillsResult,
  fetchWorkerSkills, setWorkerSkillPreload,
  skillMatrixCandidates, skillAssignDiff, skillAssignDiffSummary,
  preloadToggleMessage, isValidSkillName, downloadSkillZip
} from '../services/AtSkills';
import { saveCachedFileWithPicker } from '../services/MediaActions';
import { hostContext } from '../services/HostContext';

@Component
export struct WorkerSkillMatrixPanel {
  workerName: string = '';
  // 该 worker 所属团队（目录 ?team= 参数；standalone worker = 空串 → 不带参）
  team: string = '';
  // preload runtime 门（Web isQwenpawOnlyDisabled 同语义）：非 qwenpaw 且
  // 非空的 runtime → preload 开关整体禁用 + 段内注；空串 = 老 worker 无
  // runtime 字段，Web 判据放行不误伤。宿主 WorkerResourcePanel 已从 worker
  // 详情取 runtime 传入。
  runtime: string = '';
  // L1 账号（controller token）→ 可编辑分配层；false = 只读（编辑入口隐藏 +
  // 标题注；preload 写权限仍由服务端 403 最终判定）
  l1: boolean = false;
  // 保存/preload 成功后回调（TeamPage loadAll 刷新 worker 详情侧）
  onChanged: () => void = (): void => {};
  // 嵌入模式（Web WorkerResourcePanel 嵌入同语义）：true = 宿主于资源管理
  // 容器页签——隐藏自身段头（容器页签即标题），内容恒展开渲染（open 恒 true、
  // 无收起响应），卡片外框/缩进 margin 由容器接管（避免双框）。默认 false =
  // 原独立挂载行为不变（直接挂载路径退役但保留可用）。
  embedded: boolean = false;

  @State open: boolean = false;
  // 分配层：''(未加载) | 'loading' | 'err' | 'ready'
  @State assignedState: string = '';
  @State assigned: string[] = [];
  @State assignedError: string = '';
  // 技能热重载能力（上游 #1829）：随分配层同一次 GET /workers/{name} 读出；
  // skillHotReloadSet=false（字段未下发/老控制器）→ 能力行完全不渲染。
  @State skillHotReload: boolean = false;
  @State skillHotReloadSet: boolean = false;
  // 物化层：''(未加载) | 'loading' | 'off'(404 版本门) | 'err' | 'ready'
  @State matState: string = '';
  @State matSkills: WorkerRuntimeSkill[] = [];
  @State matError: string = '';
  // 分配层编辑态（l1 点「编辑分配」进入）
  @State editing: boolean = false;
  @State saving: boolean = false;
  @State candidates: string[] = [];
  @State selected: string[] = [];
  @State addName: string = '';
  // 目录候选：''(未加载) | 'loading' | 'err' | 'ready'
  @State catalogState: string = '';
  @State catalog: SkillCatalogItem[] = [];
  @State catalogError: string = '';
  // preload 在途技能名（'' = 无在途；期间全部开关禁用）
  @State busyPreload: string = '';
  // preload 403 → 该行开关禁用（转只读）；404 → 隐藏该行开关（版本门）
  @State preloadReadonly: string[] = [];
  @State preloadGated: string[] = [];
  // 候选下载（Web skillDlState 同款）：busy=防重复点击；gone=404/405 隐藏按钮
  // （builtin 无存储包/老控制器无路由/越权 → 能力降级不报错）
  @State dlBusy: string[] = [];
  @State dlGone: string[] = [];
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  // 惰性加载：各路加载一次后不重拉（Web loadedRef 同款；刷新按钮手动重置）
  private loadedAssigned: boolean = false;
  private loadedMat: boolean = false;
  // 编辑开始时的分配层快照（目录异步加载完成后重建候选集用，防竞态）
  private editSnapshot: string[] = [];
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.initPanel();
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
  }

  // 初始化：conn 就绪后（refreshConnection 为 async，aboutToAppear 内同步
  // expand 会取到 null 直接空返回）——embedded 模式页签首挂即显，走原
  // expand 惰性加载路径（Web WorkerResourcePanel 懒挂载首显才取数同语义）
  private async initPanel(): Promise<void> {
    await this.refreshConnection();
    if (this.embedded && !this.cancelled) {
      this.expand();
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // ---------- 加载（惰性，两路独立） ----------

  private async loadAssigned(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.assignedState = 'loading';
    this.assignedError = '';
    this.setMsg('', '');
    try {
      // 同一 GET /workers/{name} 同时取分配层（skills）与技能热重载能力位
      // （skillHotReload/skillHotReloadSet）；不额外增加请求。
      const rec: WorkerInfo = await fetchWorkerRecord(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.assigned = rec.skills;
      this.skillHotReload = rec.skillHotReload;
      this.skillHotReloadSet = rec.skillHotReloadSet;
      this.assignedState = 'ready';
      this.loadedAssigned = true;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.assignedState = 'err';
      this.assignedError = e instanceof Error ? e.message : String(e);
      this.assigned = [];
      // 能力位同源失效：清回未声明（不残留旧结论）
      this.skillHotReload = false;
      this.skillHotReloadSet = false;
    }
  }

  private async loadMat(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.matState = 'loading';
    this.matError = '';
    this.setMsg('', '');
    try {
      // WorkerSkillsResult 三态：off=404（版本门/L2 防探测）；error=其他失败
      const res: WorkerSkillsResult = await fetchWorkerSkills(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      if (res.off) {
        // 版本门占位（Web 同口径：404 两种来源不可区分，占位文案覆盖）
        this.matState = 'off';
        this.matSkills = [];
      } else if (res.error.length > 0) {
        this.matState = 'err';
        this.matError = res.error;
        this.matSkills = [];
      } else {
        this.matSkills = res.skills;
        this.matState = 'ready';
      }
      this.loadedMat = true;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.matState = 'err';
      this.matError = e instanceof Error ? e.message : String(e);
      this.matSkills = [];
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉两路（折叠态不发起 GET；Web useEffect+loadedRef 同款）
    if (!this.loadedAssigned) {
      void this.loadAssigned();
    }
    if (!this.loadedMat) {
      void this.loadMat();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // 手动刷新：重置两路重拉（preload 门控状态随物化层重读复位）
  private refresh(): void {
    this.loadedAssigned = false;
    this.loadedMat = false;
    this.preloadReadonly = [];
    this.preloadGated = [];
    void this.loadAssigned();
    void this.loadMat();
  }

  // ---------- 分配层编辑 / 保存 / 取消 ----------

  // 进入编辑：快照 + 候选 = 已分配 ∪ 目录（目录异步拉取，完成后重建候选）
  private startEdit(): void {
    if (!this.l1 || this.assignedState !== 'ready') {
      return;
    }
    this.editSnapshot = [...this.assigned];
    this.selected = [...this.assigned];
    this.candidates = skillMatrixCandidates(this.assigned, []);
    this.addName = '';
    this.editing = true;
    this.setMsg('', '');
    if (this.catalogState.length === 0) {
      void this.loadCatalog();
    }
  }

  // 目录候选（编辑开始时懒拉；L2 带 ?team= 为防探测契约，L1 同带 team
  // = 团队 scope 目录）
  private async loadCatalog(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.catalogState = 'loading';
    this.catalogError = '';
    try {
      const items: SkillCatalogItem[] = await fetchSkillCatalog(c, this.team);
      if (this.cancelled) {
        return;
      }
      this.catalog = items;
      this.catalogState = 'ready';
      // 候选 = 编辑快照 ∪ 目录名（重建；勾选态在 selected 不受影响）
      const names: string[] = [];
      for (const it of items) {
        names.push(it.name);
      }
      this.candidates = skillMatrixCandidates(this.editSnapshot, names);
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.catalogState = 'err';
      this.catalogError = e instanceof Error ? e.message : String(e);
      // 目录失败降级：候选 = 已分配全集（Web catalog undefined 同款），
      // 仍可保存（不丢已分配项）
    }
  }

  // 候选勾选/取消（selected 即分配草稿集；整序稳定）
  private toggleCandidate(name: string, on: boolean): void {
    if (on) {
      if (!this.selected.includes(name)) {
        const next: string[] = [...this.selected, name];
        next.sort();
        this.selected = next;
      }
    } else if (this.selected.includes(name)) {
      this.selected = this.selected.filter((n: string): boolean => n !== name);
    }
    this.setMsg('', '');
  }

  // 手工补录未列目录的名称（校验复用 AtSkills.isValidSkillName，与上传同域）
  private addCandidate(): void {
    const nm: string = this.addName.trim();
    if (nm.length === 0) {
      return;
    }
    if (!isValidSkillName(nm)) {
      this.setMsg('err', t($r('app.string.at_skmatrix_name_invalid')));
      return;
    }
    if (!this.candidates.includes(nm)) {
      const next: string[] = [...this.candidates, nm];
      next.sort();
      this.candidates = next;
    }
    if (!this.selected.includes(nm)) {
      const sel: string[] = [...this.selected, nm];
      sel.sort();
      this.selected = sel;
    }
    this.addName = '';
    this.setMsg('', '');
  }

  private cancelEdit(): void {
    this.editing = false;
    this.setMsg('', '');
  }

  private async saveEdit(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.saving || !this.l1) {
      return;
    }
    const skills: string[] = [...this.selected];
    skills.sort();
    this.saving = true;
    this.setMsg('', '');
    try {
      // 整字段替换（Web saveWorkerSkills 同款：PUT 只发 skills，空数组=全清）
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.hasSkills = true;
      p.skills = skills;
      const r = await updateWorker(c, this.workerName, p);
      if (this.cancelled) {
        return;
      }
      if (!r.ok) {
        // 403 = Controller 拒绝当前角色（mutate failText 归一 'HTTP 403: ...'）
        if (r.failText.startsWith('HTTP 403')) {
          this.setMsg('err', t($r('app.string.at_skmatrix_perm_denied')));
        } else {
          this.setMsg('err', r.failText.length > 0 ? r.failText : t($r('app.string.at_skmatrix_save_failed')));
        }
        return;
      }
      // 服务端已接受 = 新分配层 → 本地基线推进 + 退出编辑（Web baseMatrix 同款）
      this.assigned = skills;
      this.editing = false;
      this.setMsg('ok', `${tf($r('app.string.at_skmatrix_saved'), this.workerName)}`
        + ` ${skillAssignDiffSummary(skillAssignDiff(this.editSnapshot, skills))}`);
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.setMsg('err', e instanceof Error ? e.message : String(e));
    } finally {
      this.saving = false;
    }
  }

  // ---------- preload 开关（乐观更新 + 失败回滚 + 确认后提示） ----------

  // preload 仅 qwenpaw 运行时支持（Web isQwenpawOnlyDisabled 同判据：
  // 空/qwenpaw → 放行，其余非空 → 禁用；trim+lowercase 归一同 Web）
  private preloadRuntimeGated(): boolean {
    const r: string = this.runtime.trim().toLowerCase();
    return r.length > 0 && r !== 'qwenpaw';
  }

  // 单行回写（新数组整体重赋触发重渲染；ForEach key 含终态 → 该行重建）
  private applyPreload(name: string, value: boolean): void {
    const next: WorkerRuntimeSkill[] = [];
    for (const s of this.matSkills) {
      if (s.name === name) {
        const c: WorkerRuntimeSkill = new WorkerRuntimeSkill();
        c.name = s.name;
        c.enabled = s.enabled;
        c.preload = value;
        c.description = s.description;
        c.versionText = s.versionText;
        c.source = s.source;
        c.emoji = s.emoji;
        c.channels = s.channels;
        next.push(c);
      } else {
        next.push(s);
      }
    }
    this.matSkills = next;
  }

  private async togglePreload(s: WorkerRuntimeSkill, next: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busyPreload.length > 0 || this.matState !== 'ready') {
      return;
    }
    if (this.preloadGated.includes(s.name) || this.preloadReadonly.includes(s.name)) {
      return;
    }
    this.busyPreload = s.name;
    this.setMsg('', '');
    // 乐观更新（Web setMatByWorker map 同款；失败回滚）
    this.applyPreload(s.name, next);
    try {
      await setWorkerSkillPreload(c, this.workerName, s.name, next);
      if (this.cancelled) {
        return;
      }
      // 成功文案 PUT 确认后才给（Web toast 后置同口径；仓内一致：内联 msg 行）
      this.setMsg('ok', preloadToggleMessage(s.name, next));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      // 失败回滚
      this.applyPreload(s.name, !next);
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = Number(err.message.startsWith('HTTP ') ? err.message.slice(5, 8) : '');
      if (st === 403) {
        // 团队 Leader 只读 / L2 跨团队 → 该行开关转只读（Web 403 toast 同款）
        this.preloadReadonly = [...this.preloadReadonly, s.name];
        this.setMsg('err', t($r('app.string.at_skmatrix_preload_perm_denied')));
      } else if (st === 404) {
        // worker 无此技能 / qwenpaw<2.2.1 版本门 / L2 防探测 → 隐藏该行开关
        this.preloadGated = [...this.preloadGated, s.name];
        this.setMsg('err', t($r('app.string.at_skmatrix_preload_404')));
      } else if (st === 502) {
        this.setMsg('err', t($r('app.string.at_skmatrix_preload_502')));
      } else {
        this.setMsg('err', `${t($r('app.string.at_skmatrix_preload_fail'))}：${err.message}`);
      }
    } finally {
      this.busyPreload = '';
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // 候选行描述/来源（目录项查得则显；未列目录项 = 空）
  private catalogItemOf(name: string): SkillCatalogItem | null {
    for (const it of this.catalog) {
      if (it.name === name) {
        return it;
      }
    }
    return null;
  }

  // 候选行来源文案（目录项命中才显；未命中 = 空串）。@Builder 内不允许局部声明，
  // 故在 helper 里取局部变量判空后再用，替代原先的非空断言 !。
  private catalogSourceOf(name: string): string {
    const it: SkillCatalogItem | null = this.catalogItemOf(name);
    return it === null ? '' : it.source;
  }

  // 候选行描述文案（同上；未命中 = 空串）
  private catalogDescriptionOf(name: string): string {
    const it: SkillCatalogItem | null = this.catalogItemOf(name);
    return it === null ? '' : it.description;
  }

  // ---------- 候选下载（Web SkillCenterMatrix 候选卡 download 钮同款） ----------

  // 键 = team::name（单 Worker 上下文 team 恒定，防跨 worker 串态）
  private dlKey(name: string): string {
    return `${this.team}::${name}`;
  }

  // Web skillDlState：gone 隐藏按钮，busy 防重复点击
  private dlStateOf(name: string): string {
    const key: string = this.dlKey(name);
    if (this.dlGone.indexOf(key) >= 0) {
      return 'gone';
    }
    if (this.dlBusy.indexOf(key) >= 0) {
      return 'busy';
    }
    return 'ready';
  }

  // 下载技能 zip → 落 cacheDir → 系统分享 picker（SkillsPage.downloadCatalog
  // 同款通道：downloadSkillZip + saveCachedFileWithPicker）
  private async downloadCandidate(name: string): Promise<void> {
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
      const bytes: Uint8Array = await downloadSkillZip(c, name, this.team);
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
      this.setMsg('ok', tf($r('app.string.at_skills_download_start'), name));
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('HTTP 404') >= 0 || msg.indexOf('HTTP 405') >= 0) {
        // builtin 无存储包 / 老控制器无路由 / 越权隐藏 → 隐藏该操作（能力降级，不报错）
        const gone: string[] = this.dlGone.slice();
        gone.push(key);
        this.dlGone = gone;
      } else {
        this.setMsg('err', tf($r('app.string.at_skills_download_fail'), msg));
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

  // ---------- UI ----------

  @Builder
  collapsedHeader() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(this.titleText())
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .width('100%')
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.expand();
    })
  }

  // 标题（Web 卡题同款口径：非 L1 注只读——写权限最终服务端 403 判定）
  private titleText(): string {
    const base: string = t($r('app.string.at_skmatrix_title'));
    return this.l1 ? base : `${base}${t($r('app.string.at_skmatrix_l2_note'))}`;
  }

  // 分配层 chip（声明分配）
  @Builder
  assignedChip(name: string) {
    Text(name)
      .fontSize(UiTokens.fsChip)
      .fontFamily('monospace')
      .fontColor($r('app.color.text_primary_strong'))
      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
      .borderRadius(UiTokens.chipRadius)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
      .margin({ right: 6, bottom: 4 })
  }

  // 分配层区（展示态）：chip 组 + 编辑入口（l1-only）+ 两层背离注
  @Builder
  assignedSection() {
    Row({ space: 6 }) {
      Text(t($r('app.string.at_skmatrix_assigned_head')))
        .fontSize(UiTokens.fsChip)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
      Blank()
      if (this.l1 && !this.editing) {
        Button(t($r('app.string.at_skmatrix_edit')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .enabled(this.assignedState === 'ready' && !this.saving)
          .onClick((): void => {
            this.startEdit();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    if (this.assignedState === 'loading') {
      Text(t($r('app.string.common_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.assignedState === 'err') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_skmatrix_assigned_fail'))}：${this.assignedError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.loadedAssigned = false;
            void this.loadAssigned();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (this.assignedState === 'ready') {
      if (this.editing) {
        this.editSection()
      } else {
        if (this.assigned.length === 0) {
          Text(t($r('app.string.at_skmatrix_none')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        } else {
          Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
            ForEach(this.assigned, (name: string): void => {
              this.assignedChip(name)
            }, (name: string): string => `asg:${name}`)
          }
          .width('100%')
        }
        // 两层背离注（分配层空 + 物化层非空 = 团队物化/内置技能，正常现象）
        if (this.assigned.length === 0 && this.matState === 'ready' && this.matSkills.length > 0) {
          Text(t($r('app.string.at_skmatrix_diverge_note')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
        }
      }
    }
  }

  // 编辑态单候选行（Web 矩阵格勾选同款）：勾选 + name(monospace) + 来源/描述
  @Builder
  candidateRow(name: string) {
    Row({ space: 8 }) {
      Toggle({ type: ToggleType.Checkbox, isOn: this.selected.includes(name) })
        .selectedColor(accentColor(this.isDark))
        .enabled(!this.saving)
        .onChange((on: boolean): void => {
          this.toggleCandidate(name, on);
        })
      Text(name)
        .fontSize(UiTokens.fsCaption)
        .fontFamily('monospace')
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.catalogItemOf(name) !== null) {
        if (this.catalogSourceOf(name).length > 0) {
          Text(this.catalogSourceOf(name))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(4)
            .border({ width: 1, color: $r('app.color.line') })
        }
        Text(this.catalogDescriptionOf(name))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      // 下载技能包（Web 候选卡 download 钮同款：gone 隐藏=能力降级不报错，
      // busy 显「下载中」防重复点击）
      if (this.dlStateOf(name) !== 'gone') {
        Button(this.dlStateOf(name) === 'busy'
          ? t($r('app.string.at_skills_downloading'))
          : t($r('app.string.common_download')))
          .fontSize(UiTokens.fsChip)
          .height(24)
          .padding({ left: 8, right: 8 })
          .borderRadius(12)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .stateEffect(false)
          .enabled(!this.saving)
          .onClick((): void => {
            void this.downloadCandidate(name);
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 3, bottom: 3 })
  }

  // 编辑态：目录候选勾选（并集口径）+ 手工补录 + 保存/取消
  @Builder
  editSection() {
    Column({ space: 6 }) {
      Text(t($r('app.string.at_skmatrix_catalog')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      if (this.catalogState === 'loading') {
        Text(t($r('app.string.at_skmatrix_catalog_loading')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      if (this.catalogState === 'err') {
        Text(`${t($r('app.string.at_skmatrix_catalog_fail'))}：${this.catalogError}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      if (this.candidates.length === 0 && this.catalogState !== 'loading') {
        Text(t($r('app.string.at_skmatrix_catalog_empty')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      ForEach(this.candidates, (name: string): void => {
        this.candidateRow(name)
      }, (name: string): string => `cand:${name}`)
      Row({ space: 6 }) {
        TextInput({ text: this.addName, placeholder: t($r('app.string.at_skmatrix_ph_skill_name')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .onChange((v: string): void => {
            this.addName = v;
          })
        Button(t($r('app.string.at_skmatrix_add')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 12, right: 12 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .stateEffect(false)
          .enabled(!this.saving)
          .onClick((): void => {
            this.addCandidate();
          })
      }
      .width('100%')
      Row({ space: 8 }) {
        Button(t($r('app.string.common_save')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 16, right: 16 })
          .borderRadius(15)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .enabled(!this.saving)
          .stateEffect(false)
          .onClick((): void => {
            void this.saveEdit();
          })
        Button(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 16, right: 16 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .enabled(!this.saving)
          .stateEffect(false)
          .onClick((): void => {
            this.cancelEdit();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(6)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
  }

  // 物化层单行（Web 物化层行压缩行式）：启用态圆点（Web 6px dot：enabled
  // 绿/禁用灰；移动端无 hover tooltip → 禁用再补「已禁用」徽章）+ emoji(无则📦)
  // + name(monospace) + source 徽章(原值直显：builtin/custom/shared 等) +
  // 描述(单行截断) + preload 开关(小 Toggle) + 「物化未声明」标记（物化有、
  // 分配层无）
  @Builder
  matRow(s: WorkerRuntimeSkill) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        // 启用态圆点（Web matRow 同款 6px dot：#52c41a→status_success /
        // #bbb→text_tertiary 语义对位）
        Column() {}
          .width(6)
          .height(6)
          .borderRadius(3)
          .layoutWeight(0)
          .backgroundColor(s.enabled ? $r('app.color.status_success') : $r('app.color.text_tertiary'))
        Text(s.emoji.length > 0 ? s.emoji : '📦')
          .fontSize(UiTokens.fsSecondary)
        Text(s.name)
          .fontSize(UiTokens.fsSecondary)
          .fontFamily('monospace')
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (s.source.length > 0) {
          Text(s.source)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(4)
            .border({ width: 1, color: $r('app.color.line') })
        }
        // 已禁用徽章（Web dot hover title「已禁用」的移动端显式化；
        // enabled 默认 true，仅显式 false 才显）
        if (s.enabled === false) {
          Text(t($r('app.string.at_skmatrix_disabled')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(4)
            .border({ width: 1, color: $r('app.color.line') })
        }
        // 未分配标记（物化层有、分配层无 → 物化未声明但可调用）
        if (this.assignedState === 'ready' && !this.assigned.includes(s.name)) {
          Text(t($r('app.string.at_skmatrix_unassigned_tag')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.warning_bg'))
        }
        Text(s.description.length > 0 ? s.description : '-')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // preload 开关行（404 版本门 → 整行隐藏；403 → 禁用只读）
      if (!this.preloadGated.includes(s.name)) {
        Row({ space: 4 }) {
          Text(t($r('app.string.at_skmatrix_preload')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          Toggle({ type: ToggleType.Switch, isOn: s.preload })
            .selectedColor(accentColor(this.isDark))
            .enabled(this.busyPreload.length === 0
              && !this.preloadReadonly.includes(s.name)
              && !this.preloadRuntimeGated())
            .onChange((on: boolean): void => {
              void this.togglePreload(s, on);
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(6)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
  }

  // 物化层区（加载态/版本门/错误/行列表）
  @Builder
  matSection() {
    Text(t($r('app.string.at_skmatrix_materialized_head')))
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_secondary'))
    // runtime 门注（Web RuntimeNotice「此功能仅支持 QwenPaw 运行时的 Worker」
    // 同语义，移动端内联为段注；tooltip 不可移植）
    if (this.preloadRuntimeGated()) {
      Text(`${t($r('app.string.at_skmatrix_preload_gate'))}（${this.runtime}）`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    if (this.matState.length === 0 || this.matState === 'loading') {
      Text(t($r('app.string.common_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.matState === 'off') {
      // 版本门占位（Web 同款：404 两种来源不可区分，占位文案覆盖）
      Column({ space: 4 }) {
        Text(t($r('app.string.at_skmatrix_gate_404')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_skmatrix_gate_404_sub')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
    }
    if (this.matState === 'err') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_skmatrix_mat_fail'))}：${this.matError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.loadedMat = false;
            void this.loadMat();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (this.matState === 'ready') {
      if (this.matSkills.length === 0) {
        Text(t($r('app.string.at_skmatrix_none')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      } else {
        ForEach(this.matSkills, (s: WorkerRuntimeSkill): void => {
          this.matRow(s)
        }, (s: WorkerRuntimeSkill): string =>
          // key 含 preload 终态：乐观更新/回滚后 key 变 → 行重建（防同 key 复用旧行）
          `mat:${s.name}|${s.preload ? 1 : 0}`)
      }
    }
  }

  @Builder
  panelBody() {
    // 技能热重载能力行（上游 #1829）：仅字段显式声明（skillHotReloadSet）才渲染；
    // 未声明（老控制器/列表投影）不产生任何节点 → 老控制器面板与改造前一致。
    // 支持=success 色 chip；不支持=中性 chip（沿用面板 card_surface/line 风格）。
    if (this.skillHotReloadSet) {
      Row({ space: 6 }) {
        Text(t($r('app.string.at_skmatrix_hot_reload')))
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
        Text(this.skillHotReload
          ? t($r('app.string.at_skmatrix_hot_reload_on'))
          : t($r('app.string.at_skmatrix_hot_reload_off')))
          .fontSize(UiTokens.fsChip)
          .fontColor(this.skillHotReload
            ? $r('app.color.status_success')
            : $r('app.color.text_tertiary'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor(this.skillHotReload
            ? $r('app.color.success_bg')
            : $r('app.color.card_surface'))
          .border({ width: 1, color: $r('app.color.line') })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    this.assignedSection()
    // 双层分隔（两节独立加载、独立错误态）
    Divider()
      .strokeWidth(1)
      .color($r('app.color.line'))
      .margin({ top: 6, bottom: 2 })
    this.matSection()
    if (this.msgText.length > 0) {
      Text(this.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .width('100%')
    }
  }

  build() {
    Column() {
      if (!this.embedded && !this.open) {
        this.collapsedHeader()
      } else {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            // embedded：隐藏 ▾ + 标题（容器页签即标题；Web sheet 去折叠标题行同语义）
            if (!this.embedded) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.collapse();
                })
              Text(this.titleText())
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            // 单 Worker 上下文：定显名字（Web onlyWorker 同款，无选择器）
            Text(this.workerName)
              .fontSize(UiTokens.fsChip)
              .fontFamily('monospace')
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(UiTokens.chipRadius)
              .backgroundColor($r('app.color.card_surface'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Button(t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsChip)
              .height(26)
              .padding({ left: 10, right: 10 })
              .borderRadius(13)
              .fontColor(Color.White)
              .backgroundColor(accentColor(this.isDark))
              .stateEffect(false)
              .enabled(this.busyPreload.length === 0 && !this.saving
                && this.assignedState !== 'loading' && this.matState !== 'loading')
              .onClick((): void => {
                this.refresh();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          this.panelBody()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        // embedded：卡片外框/内 padding 由容器接管（避免双框）
        .padding(this.embedded ? 0 : 10)
        .borderRadius(this.embedded ? 0 : 8)
        .border({ width: this.embedded ? 0 : 1, color: this.embedded ? Color.Transparent : $r('app.color.line') })
        .backgroundColor(this.embedded ? Color.Transparent : $r('app.color.card_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.embedded ? 0 : 8, left: this.embedded ? 0 : 22 })
  }
}
