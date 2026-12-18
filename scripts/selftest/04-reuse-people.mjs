/*
 * 复用 / 共享核心 / @Builder 选中态耐久不变量：
 *   - errMsg 单点（ErrorText）、httpDetailOf 单点（HttpErrorText）与 4 份不等价保留注释、
 *          buildWorkflowDag 死代码已删、Manager 状态卡 kvRow 单参对象字面量（在 ManagerStatusCard）；
 *   - PeoplePageCore 单点（ManageDialogOps / loadAllTeam / loadAllHumans / 六态 / 轮询）、
 *          页壳只留路由壳、路由不变、无 @BuilderParam、L1 重置密码门 adminAllowed；
 *   - ManageHumanAccessDialog 团队/Worker chip 选中态不再按值传参、ForEach key 含选中位。
 * 注：不绑定 git diff / 行数白名单（那些是一次性断言，留在 .cache/）。
 */
import { src, stripComments } from './lib.mjs';

function countOf(text, needle) {
  let n = 0;
  let i = 0;
  while (true) {
    const j = text.indexOf(needle, i);
    if (j < 0) {
      return n;
    }
    n++;
    i = j + needle.length;
  }
}

export async function run(t) {
  // ── errMsg / httpDetailOf 单点 ───────────────────────────────────
  const errorText = src('services/ErrorText.ets');
  t.eq('ErrorText.errMsg 唯一定义', (errorText.match(/function errMsg\s*\(/g) || []).length, 1);
  t.eq('errMsg 规范实现（e.message ? e.message : String(e)）', /return e\.message \? e\.message : String\(e\);/.test(errorText), true);
  const errMsgDefs = [];
  const allEts = [];
  // 轻量遍历：只扫 services/ 与 components/ 下 .ets（递归）
  const { readdirSync } = await import('node:fs');
  const { join } = await import('node:path');
  const { ETS } = await import('./lib.mjs');
  const walk = (dir) => {
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      const p = join(dir, e.name);
      if (e.isDirectory()) {
        walk(p);
      } else if (e.name.endsWith('.ets')) {
        allEts.push(p);
      }
    }
  };
  walk(ETS);
  for (const p of allEts) {
    const raw = (await import('node:fs')).readFileSync(p, 'utf8');
    if (/function errMsg\s*\(/.test(stripComments(raw))) {
      errMsgDefs.push(p.slice(ETS.length + 1));
    }
  }
  t.eq('全仓仅 ErrorText.ets 定义 errMsg（14 份拷贝已收口）', errMsgDefs.sort(), ['services/ErrorText.ets']);
  t.notHas('ConnectionService 不再内联 errMsg 三元', src('services/ConnectionService.ets'), 'const msg: string = e.message ? e.message : String(e);');
  t.hasAll('ConnectionService 使用共享 errMsg', src('services/ConnectionService.ets'), ['import { errMsg } from \'./ErrorText\';', 'const msg: string = errMsg(e);']);

  const httpErr = src('services/HttpErrorText.ets');
  t.hasAll('HttpErrorText.httpDetailOf 单点 + 记录 4 份不等价保留', httpErr, [
    'export function httpDetailOf(', 'AtConfig', 'AtSkills', 'AtTeamFiles', 'AtUpgrade', '未合并'
  ]);
  t.hasAll('teamMutate 用 httpDetailOf（本地 detailOf 已删）', src('services/team/teamMutate.ets'), [
    "import { httpDetailOf } from '../HttpErrorText';", 'httpDetailOf(resp)'
  ]);
  t.notHas('teamMutate 无本地 detailOf', src('services/team/teamMutate.ets'), 'function detailOf(');
  t.hasAll('WorkerRc 用 httpDetailOf（detailOfResp 已删）', src('services/WorkerRc.ets'), [
    "import { httpDetailOf } from './HttpErrorText';", 'httpDetailOf(resp)'
  ]);
  t.notHas('WorkerRc 无 detailOfResp', src('services/WorkerRc.ets'), 'function detailOfResp');
  t.hasAll('crdCore/teamDetail/teamManager 接入 httpDetailOf', src('services/crd/crdCore.ets') + '\n' + src('services/team/teamDetail.ets') + '\n' + src('services/team/teamManager.ets'), [
    'httpDetailOf(resp)'
  ]);
  t.notHas('无任何文件从 teamMutate 导入 detailOf', allEts.map((p) => src(p.slice(ETS.length + 1))).join('\n'), "detailOf } from './teamMutate'");

  // ── 死 DAG builder 删除 ──────────────────────────────────────────
  const wfDag = src('services/workflow/wfDagLive.ets');
  t.notHas('wfDagLive 不再有 buildWorkflowDag', wfDag, 'function buildWorkflowDag');
  t.notHas('wfDagLive 不再有 DAG_* 常量声明', wfDag, 'const DAG_');
  t.notHas('AtWorkflow 不再再导出 buildWorkflowDag（代码）', stripComments(src('services/AtWorkflow.ets')), 'buildWorkflowDag');
  t.hasAll('AtWorkflow 仍导出 wfDagLive 现存能力', src('services/AtWorkflow.ets'), [
    'WfLiveOverlay', 'liveOverlayFromEvent', 'isTerminalRunStatus', 'roomMatchesProject', 'activityProjectFor'
  ]);
  {
    const hits = [];
    for (const p of allEts) {
      const raw = (await import('node:fs')).readFileSync(p, 'utf8');
      if (stripComments(raw).includes('buildWorkflowDag')) {
        hits.push(p.slice(ETS.length + 1));
      }
    }
    t.eq('buildWorkflowDag 全仓 0 代码引用', hits, []);
  }
  t.hasAll('WfPanelsTopo 自持 DAG 构建未受影响', src('components/WfPanelsTopo.ets'), ['export function buildTopoDagLayered']);

  // ── Manager 状态卡 kvRow 单参对象字面量（按引用；自 TeamManagerPane 拆出到
  // ManagerStatusCard，语义逐字保留——旧 TeamManagerPane 壳不再内联 kvRow）────────────
  const pane = src('components/team-manager/ManagerStatusCard.ets');
  const mgrPane = src('components/team/TeamManagerPane.ets');
  t.hasAll('kvRow 参数袋 + 单参读取（ManagerStatusCard）', pane, [
    'class KvRowParams', 'kvRow(params: KvRowParams) {',
    'Text(params.label)', 'Text(params.value.length > 0 ? params.value : \'–\')'
  ]);
  t.notHas('旧 kvRow(label, value) 签名已删', pane, 'kvRow(label: string, value: string)');
  t.ok('kvRow 调用点全为对象字面量（无按值多参）', !/this\.kvRow\('/.test(pane) && !/this\.kvRow\(t\(/.test(pane));
  t.eq('kvRow 调用点数量 = 7（ManagerStatusCard）', countOf(pane, 'this.kvRow({'), 7);
  t.eq('TeamManagerPane 壳不再内联 kvRow 定义（迁出，无重复定义）', [countOf(mgrPane, 'class KvRowParams'), countOf(mgrPane, 'this.kvRow({')], [0, 0]);

  // ── PeoplePageCore 共享核心 / 页壳只留壳 ─────────────────────────
  const core = src('components/manage/PeoplePageCore.ets');
  const accessPage = src('pages/TeamAccessPage.ets');
  const memberPage = src('pages/TeamMemberListPage.ets');
  t.eq('ManageDialogOps 只在核心构造一次', countOf(core, 'new ManageDialogOps('), 1);
  t.eq('loadAllTeam / loadAllHumans 在核心各定义一次', [countOf(core, 'private async loadAllTeam('), countOf(core, 'private async loadAllHumans(')], [1, 1]);
  t.hasAll('六态/慢加载/重试/轮询/快照在核心', core, [
    'startSlowWatch', 'stopSlowWatch', 'scheduleAutoRetry', 'clearRetryTimer',
    'LOAD_TIMEOUT_MS', 'LOAD_SLOW_MS', 'loadTeamSnapshot', 'saveHumansSnapshot'
  ]);
  t.hasAll('核心复用 onQuota/onResetPassword/canResetPwd/adminAllowed', core, [
    'onQuota', 'onResetPassword', 'canResetPwd: this.adminAllowed(),', 'hasToken: this.admin !== null,'
  ]);
  t.hasAll('两页壳传 isDark/stack/memberMode', accessPage + '\n' + memberPage, ['PeoplePageCore({', 'memberMode: false', 'memberMode: true']);
  for (const [name, page] of [['TeamAccessPage', accessPage], ['TeamMemberListPage', memberPage]]) {
    const code = stripComments(page);
    t.notHas(`${name} 不再内联 ManageTwoPane/StateView/旧详情逻辑`, code, 'ManageTwoPane(');
    t.notHas(`${name} 不再内联人物列表状态机（l1Body/peopleDetailBody）`, code, 'peopleDetailBody(');
    t.notHas(`${name} 不再构造 ManageDialogOps`, code, 'new ManageDialogOps(');
    t.notHas(`${name} 无 @BuilderParam`, code, '@BuilderParam');
  }
  t.notHas('核心无 @BuilderParam（状态收进 @Component 自身）', stripComments(core), '@BuilderParam');
  t.notHas('核心无 promptAction.showToast', core, 'promptAction.showToast');
  t.hasAll('路由表保留 teamaccess/teammember/workerdetail', src('../resources/base/profile/router_map.json'), [
    'teamaccess', 'teammember', 'workerdetail'
  ]);

  // ── ManageHumanAccessDialog 选中态刷新（对象字面量 + key 含选中位）──
  const access = src('components/manage/ManageHumanAccessDialog.ets');
  t.hasAll('nameChip 改单参对象参数袋（按引用）', access, [
    'class NameChipParam', 'nameChip(p: NameChipParam)', 'Text(p.name)', '.onClick(p.onPick)'
  ]);
  t.notHas('旧 nameChip(name, selected, onPick) 按值传状态已删', access, 'nameChip(name: string, selected: boolean, onPick: () => void)');
  t.hasAll('调用点传对象字面量（含 selected 字段）', access, [
    'this.nameChip({', 'selected: this.overlayTeams.indexOf(team) >= 0,', 'selected: this.overlayWorkers.indexOf(w) >= 0,'
  ]);
  t.hasAll('ForEach key 编入选中位（选中态变化触发重建）', access, [
    '`ac:t:${team}:${this.overlayTeams.indexOf(team) >= 0 ? 1 : 0}`',
    '`ac:w:${w}:${this.overlayWorkers.indexOf(w) >= 0 ? 1 : 0}`'
  ]);
  t.eq('权限档位 chip 仍仅 L1/L2 两档（不回归）', countOf(access, 'this.levelChip('), 2);
  t.notHas('权限弹窗不再出现 L3 键', stripComments(access), '_l3');
  // 拆分后的 settings 分区均为 @Prop 自定义组件；不应再有按值传状态的 @Builder 调用
  const settingsFiles = [
    'pages/SettingsPage.ets',
    'pages/AccountCenterPage.ets', // 地址表单宿主整页（同源约束）
    'components/settings/SettingsAddressSections.ets',
    'components/settings/SettingsAuthSections.ets',
    'components/settings/SettingsExportSection.ets',   // 原 SettingsBackupSections 导出域
    'components/settings/SettingsImportEntry.ets',     // 原 SettingsBackupSections 导入行
    'components/settings/SettingsMiscSections.ets',
    'components/settings/SettingsStorageSection.ets',
    'components/settings/SettingsTestResult.ets',
    'components/settings/SettingsAppearanceSection.ets',
    'components/settings/SettingsStateViews.ets'
  ].map((f) => src(f)).join('\n');
  t.notHas('4: settings 分区未回退为按值传 @Builder 参数袋', settingsFiles, 'this.testRows(');
  t.notHas('4: settings 无 entryDerivedRow 派生回读（代码；注释保留清理说明）', stripComments(settingsFiles), 'entryDerivedRow');
}
