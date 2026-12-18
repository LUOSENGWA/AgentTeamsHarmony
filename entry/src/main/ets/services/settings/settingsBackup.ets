/*
 * 设置页 · 备份/导出/导入纯逻辑。
 *
 * 覆盖：导出沙箱文件命名与落盘、导入 envelope 分档（v4 自包含信封 / bad-v4 形状错误 /
 * old 旧版格式 / 其它文本 plain）与失败文案、沙箱最近导出文件名挑选。
 * 零 ArkUI（UI 状态与弹窗在 components/settings/ImportDialog|SettingsExportSection，
 * 导出域宿主「账号与服务器」页；门密码状态读取/校验/预检函数群随持久门
 * export_key.json 一并删除）。
 *
 * 行为保持（与拆分前 SettingsPage 逐条等价）：
 *   - 导入分档 = v===4 → validateV4EnvelopeShape 通过 = 'v4' / 不通过 = 'bad-v4'
 *     （shapeErr → 导入失败键渲染，不落盘）；其余一切对象（v3/v2/v1 或裸配置，含无 v 字段
 *     的对象）= 'old'（旧版导出格式不再支持 → 可读错误，提示用新版 App 重新导出）；
 *     非对象 JSON / 解析失败 = plain（落回 validateConfigImportText 给出可读错误）；
 *   - 沙箱导出文件名 `agentteams-config-export-<ms>.json`；「最近一份」按文件名时间戳长度+
 *     字典序比较（等宽 ms 数字，更长 = 更新）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import {
  EXPORT_ENVELOPE_V,
  validateV4EnvelopeShape
} from '../local/cfgExportGate';
// i18n（Variant S，服务层 t/tf）：导入预校验失败文案走键——
// at_impex_import_failed_prefix + at_impex_errors_sep（新增，join 设计，zh 字节等价）。
import { t } from '../I18n';

export const EXPORT_FILE_PREFIX: string = 'agentteams-config-export-';

// 导入文本分档（v4 自包含信封 / bad-v4 形状错误 / old 旧版格式 / plain）：
//   v4     = 加密信封（v === EXPORT_ENVELOPE_V 且 validateV4EnvelopeShape 通过）；
//   bad-v4 = 加密信封形状错误（shapeErr 非空 → 导入失败键渲染，不落盘）；
//   old    = 其余一切对象（v3/v2/v1 或裸配置；含无 v 字段的对象）→ 旧版导出格式不再
//            可导入（可读错误，提示用新版 App 重新导出）；
//   plain  = 非对象 JSON / 解析失败（交给 validateConfigImportText 报可读错误）。
export class ImportClassification {
  kind: string = 'plain';
  shapeErr: string = '';
}

export function classifyImportText(text: string): ImportClassification {
  const out: ImportClassification = new ImportClassification();
  try {
    const parsed: Object = JSON.parse(text) as Object;
    if (parsed !== null && parsed !== undefined && typeof parsed === 'object' && !Array.isArray(parsed)) {
      const rec: Record<string, Object> = parsed as Record<string, Object>;
      const v: Object | undefined = rec['v'];
      if (v === EXPORT_ENVELOPE_V) {
        const shapeErr: string = validateV4EnvelopeShape(text);
        if (shapeErr.length > 0) {
          out.kind = 'bad-v4';
          out.shapeErr = shapeErr;
          return out;
        }
        out.kind = 'v4';
        return out;
      }
      out.kind = 'old';
      return out;
    }
  } catch (e) {
    // 非合法 JSON → plain，由 validateConfigImportText 给出可读错误
  }
  return out;
}

// 导入预校验失败文案（i18n 化：前缀键 at_impex_import_failed_prefix +
// 分隔符键 at_impex_errors_sep join；zh 渲染与旧调用点逐字相同，en 本地化）。
export function importFailedText(errs: string[]): string {
  return t($r('app.string.at_impex_import_failed_prefix')) + errs.join(t($r('app.string.at_impex_errors_sep')));
}

export function exportFileNameOf(nowMs: number): string {
  return `${EXPORT_FILE_PREFIX}${nowMs}.json`;
}

// 导出 JSON 落应用沙箱 files 目录。安全边界 = 沙箱隔离本身：
// file 模块 open 的 mode 参数是 OpenMode 访问位（非 POSIX 权限位），0600 无 API 可设；
// 文件不经用户主动「另存到」不离开设备。
export function exportFilePathOf(ctx: common.UIAbilityContext, nowMs: number): string {
  return `${ctx.filesDir}/${exportFileNameOf(nowMs)}`;
}

export function writeSandboxExportFile(ctx: common.UIAbilityContext, text: string, nowMs: number): string {
  const path: string = exportFilePathOf(ctx, nowMs);
  const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    fileIo.writeSync(f.fd, text);
  } finally {
    fileIo.closeSync(f);
  }
  return path;
}

// 「另存到」文件名：沙箱完整路径的最后一段。
export function exportFileBaseNameOf(path: string): string {
  return path.substring(path.lastIndexOf('/') + 1);
}

// 导入 sheet「载入沙箱最近导出文件」：按文件名时间戳取最新一份导出。
// 时间戳 ms 纯数字：更长 = 更新；等宽 = 字典序即数值序。
export function latestExportNameOf(names: string[]): string {
  let latest: string = '';
  for (const n of names) {
    const isNewer: boolean = latest.length === 0 || n.length > latest.length
      || (n.length === latest.length && n > latest);
    if (n.startsWith(EXPORT_FILE_PREFIX) && n.endsWith('.json') && isNewer) {
      latest = n;
    }
  }
  return latest;
}
