/*
 * 文件页视图偏好（列表 / 树 / 网格）持久化。
 * 对应插件 FilesSection 的 readStoredFilesView / writeStoredFilesView
 *（localStorage 键 manage.filesView）；鸿蒙落 Preferences，读失败静默回落列表。
 *
 * 放 components/humanfiles（而非 services/AtUiPrefs）：写范围只含本页
 * 组件与 i18n，不改其它模块；store 名沿用 UI 偏好库，键独立。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { HF_VIEW_GRID, HF_VIEW_LIST, HF_VIEW_TREE } from './HumanFilesLogic';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atFilesPrefs';
const STORE_NAME: string = 'agentteams.ui-prefs';
const KEY_FILES_VIEW: string = 'files-view';

export async function loadFilesView(context: Context): Promise<string> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await store.get(KEY_FILES_VIEW, '');
    const s: string = typeof raw === 'string' ? raw : '';
    if (s === HF_VIEW_TREE || s === HF_VIEW_GRID || s === HF_VIEW_LIST) {
      return s;
    }
    return HF_VIEW_LIST;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'loadFilesView FAIL: %{public}s',
      (e as Error).message ? (e as Error).message : String(e));
    return HF_VIEW_LIST;
  }
}

export async function saveFilesView(context: Context, view: string): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_FILES_VIEW, view);
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'saveFilesView FAIL: %{public}s',
      (e as Error).message ? (e as Error).message : String(e));
  }
}
