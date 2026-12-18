/*
 * SheetDiag.ets —— 半模态 / 全屏模态「开-显-关」证据链（半模态根因定位）。
 *
 * 背景：0.5.0.112–0.5.0.115 房间详情各面板「点击到达（探针 toast 证实）但面板不显示」，
 * 0.5.0.115 A/B（bindSheet 单向 / $$、bindContentCover）全灭；SheetGate 头注释有
 * 「req-open 后 286ms 出现一次非本组件发起的 shown=false 回写」的日志实证。
 * 静态审计（同变量双绑 / 回退路径重置 / 非响应式初值）已排除页面侧状态逻辑，
 * 嫌疑收敛到 HdsNavDestination 包裹层 —— 需要运行时证据闭环。
 *
 * 本模块是纯旁路证据通道，不参与任何开合决策：
 *   · 每条事件 → hilog（tag SHEET_DBG；`hdc shell hilog | grep SHEET_DBG` 即得）
 *   · 每条事件 → 沙箱 files/sheet-diag.log（`hdc file recv` 即得，含序号/时间戳/来源标签）
 *   · 内存环形缓冲 200 条（dump() 供后续调试入口拉取）
 * 文件 >200KB 截断重写；全部写入 try/catch，永不向 UI 抛错。
 *
 * 出厂默认关闭（SHEET_DIAG_ENABLED = false，0.5.1 起）：log/init 直接返回 —— 不写 hilog、
 * 不落盘、不维护环形缓冲；调用点（107 处 SheetDiag.log 与宿主 init）保持原样。排查
 * 「开-显-关」问题时把 SHEET_DIAG_ENABLED 临时置 true 重构建即可恢复。
 *
 * 事件词表（9 类）：
 *   open-request(:granted/:queued)   门闩裁决（SheetGate.request 内接线）
 *   state-true / state-false         isShow 写入（框架回调路径与业务直写路径，source 区分发起方）
 *   on-will-appear / on-appear       面板升起回调（BindOptions 四回调之一）
 *   on-will-disappear / on-disappear 面板回退回调（BindOptions 四回调之一）
 *   page-about-to-appear / page-about-to-disappear  宿主页面生命周期
 *
 * 接线：SheetGate.moduleSheetOptions / moduleCoverOptions 内统一接线（既有调用方零改动）；
 * 宿主页面在 aboutToAppear 调 SheetDiag.init(ctx) 激活文件通道（hilog 通道不依赖 init），
 * 并在页面生命周期与业务直写点补记事件。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0xFF01;
const LOG_TAG: string = 'SHEET_DBG';
const RING_CAP: number = 200;
const LOG_FILE_NAME: string = 'sheet-diag.log';
const LOG_MAX_BYTES: number = 200 * 1024;
// 半模态证据链总开关（出厂默认关）：关闭时 log/init 直接返回，零 hilog / 零文件写入。
const SHEET_DIAG_ENABLED: boolean = false;

export interface SheetDiagApi {
  // 注入 UIAbilityContext（宿主页面 aboutToAppear 调一次；重复调用幂等）
  init(ctx: common.UIAbilityContext): void;
  // 记一条事件（永不抛错）
  log(event: string, source: string): void;
  // 环形缓冲全量（调试用）
  dump(): string;
}

class SheetDiagImpl implements SheetDiagApi {
  private ctx: common.UIAbilityContext | null = null;
  private ring: string[] = [];
  private seq: number = 0;

  init(ctx: common.UIAbilityContext): void {
    if (!SHEET_DIAG_ENABLED) {
      return;
    }
    this.ctx = ctx;
  }

  log(event: string, source: string): void {
    if (!SHEET_DIAG_ENABLED) {
      return;
    }
    this.seq += 1;
    const line: string = `#${this.seq} ${new Date().toISOString()} ${event} [${source}]`;
    this.ring.push(line);
    if (this.ring.length > RING_CAP) {
      this.ring.shift();
    }
    try {
      hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s', line);
    } catch (e) {
      // hilog 失败不影响 UI
    }
    this.appendFile(line);
  }

  dump(): string {
    return this.ring.join('\n');
  }

  // 追加落盘；文件 >200KB 时截断重写。任何失败只告警不抛。
  private appendFile(line: string): void {
    if (this.ctx === null) {
      return;
    }
    const path: string = `${this.ctx.filesDir}/${LOG_FILE_NAME}`;
    let f: fileIo.File | null = null;
    try {
      let tooBig: boolean = false;
      try {
        const st: fileIo.Stat = fileIo.statSync(path);
        tooBig = st.size > LOG_MAX_BYTES;
      } catch (se) {
        // 文件不存在：按新建处理
      }
      f = tooBig
        ? fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
        : fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND);
      let text: string = line + '\n';
      if (tooBig) {
        text = `--- ${LOG_FILE_NAME} truncated (seq ${this.seq}) ---\n` + text;
      }
      fileIo.writeSync(f.fd, text);
    } catch (e) {
      try {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'append %{public}s FAIL: %{public}s', LOG_FILE_NAME,
          e instanceof Error ? e.message : String(e));
      } catch (he) {
        // 永不抛
      }
    } finally {
      if (f !== null) {
        try {
          fileIo.closeSync(f);
        } catch (ce) {
          // 忽略
        }
      }
    }
  }
}

export const SheetDiag: SheetDiagApi = new SheetDiagImpl();
