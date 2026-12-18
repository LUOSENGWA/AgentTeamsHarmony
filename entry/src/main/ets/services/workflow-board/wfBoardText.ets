/*
 * 工作流看板 · 文案与颜色。
 *
 * 只做「桶/键 → 文案或 Resource」：看板列标签（8 列顺序 = AtWorkflow.BOARD_COLUMNS）、
 * 排序选项与当前排序标签、看板空态文案、首聚合空态文案。
 * 派生判定在 wfBoardCore.ets；视图/轮询/弹窗仍在组件壳与视图组件。
 *
 * 行为保持（与旧看板 WorkflowBoard 同名常量/方法逐条等价）：i18n 键与文案逐字一致；不新增/不删文案。
 */
import { t, tf } from '../I18n';
import { BOARD_COLUMNS } from '../AtWorkflow';

// 看板列标签（与 AtWorkflow.BOARD_COLUMNS 顺序一致）
const COL_LABEL: Resource[] = [
  $r('app.string.at_wf_col_pending'),
  $r('app.string.at_wf_col_assigned'),
  $r('app.string.at_wf_col_in_progress'),
  $r('app.string.at_wf_col_completed'),
  $r('app.string.at_wf_col_failed'),
  $r('app.string.at_wf_col_blocked'),
  $r('app.string.at_wf_col_cancelled'),
  $r('app.string.at_wf_col_unknown')
];

// 列标签（未知列回落 unknown）
export function colLabelOf(col: string): Resource {
  const i: number = BOARD_COLUMNS.indexOf(col);
  return i >= 0 && i < COL_LABEL.length ? COL_LABEL[i] : $r('app.string.at_wf_col_unknown');
}

// 排序选项（Web antd.Select 同序同文案：时间 新→旧 / 时间 旧→新 / 按状态 / 名称 A→Z）
export function sortOptionsOf(): SelectOption[] {
  return [
    { value: t($r('app.string.at_wf_sort_time_desc')) },
    { value: t($r('app.string.at_wf_sort_time_asc')) },
    { value: t($r('app.string.at_wf_sort_status')) },
    { value: t($r('app.string.common_name')) }
  ];
}

// 当前排序标签（与 sortOptionsOf 同文案）
export function sortLabelOf(sortBy: string): string {
  if (sortBy === 'time_asc') {
    return t($r('app.string.at_wf_sort_time_asc'));
  }
  if (sortBy === 'status') {
    return t($r('app.string.at_wf_sort_status'));
  }
  if (sortBy === 'name') {
    return t($r('app.string.common_name'));
  }
  return t($r('app.string.at_wf_sort_time_desc'));
}

// 看板空态文案二分：有项目但全项目无任务图 / 无项目数据
export function boardEmptyTextOf(eventsLength: number): string {
  return eventsLength > 0
    ? tf($r('app.string.at_wf_board_empty_nodes'), eventsLength)
    : t($r('app.string.at_wf_board_empty_data'));
}

// 首聚合空态文案二分：timeout 手动重试 / 常规空（aggregating 态走 spinner 分支，不调本函数）
export function aggEmptyTextOf(aggPhase: string): string {
  return aggPhase === 'timeout'
    ? t($r('app.string.at_wf_agg_timeout'))
    : t($r('app.string.at_wf_empty'));
}
