/*
 * CcliTaskPoller.ets —— 安装/卸载任务轮询器（自
 * WorkerCodingCliPanel.ets 拆出）：1.5s 轮询、5min 封顶。
 * 普通类 + 依赖闭包（父组件 aboutToAppear 内 new 一次；cancelled/conn
 * 必须为 getter 闭包——组件实例字段在生命周期后仍会变化）。
 */
import { AtConnection } from '../../services/ConnectionStore';
import { CodingCliTask, getCliInstallTask, codingCliLabel } from '../../services/AtCodingCli';
import { t } from '../../services/I18n';

const POLL_MS: number = 1500;
const POLL_MAX_MS: number = 5 * 60 * 1000;

// 依赖闭包（父组件传入壳的活状态；写回一律经回调）
export class CcliPollDeps {
  conn: () => AtConnection | null = (): AtConnection | null => null;
  workerName: string = '';
  isCancelled: () => boolean = (): boolean => true;
  setMsg: (kind: string, text: string) => void = (_kind: string, _text: string): void => {};
  setBusy: (busy: boolean) => void = (_busy: boolean): void => {};
  onDone: () => Promise<void> = async (): Promise<void> => {};
}

export class CcliTaskPoller {
  private deps: CcliPollDeps;
  private timer: number = -1;
  private started: number = 0;

  constructor(deps: CcliPollDeps) {
    this.deps = deps;
  }

  stop(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  async poll(cli: string, taskId: string): Promise<void> {
    const c: AtConnection | null = this.deps.conn();
    if (c === null) {
      this.deps.setBusy(false);
      return;
    }
    const dn: string = this.deps.workerName;
    const tick: () => Promise<string> = async (): Promise<string> => {
      if (this.deps.isCancelled()) {
        return 'stop';
      }
      try {
        const task: CodingCliTask = await getCliInstallTask(c, dn, cli, taskId);
        if (this.deps.isCancelled()) {
          return 'stop';
        }
        if (task.state === 'done') {
          this.deps.setMsg('ok', t($r('app.string.at_ccli_task_done')).replace('{cli}', codingCliLabel(cli)));
          await this.deps.onDone();
          return 'stop';
        }
        if (task.state === 'failed') {
          let extra: string = t($r('app.string.at_ccli_install_failed'));
          if (task.stderrTail.length > 0) {
            extra = task.stderrTail;
          } else if (task.hasExitCode) {
            extra = t($r('app.string.at_ccli_exit_code')).replace('{c}', String(task.exitCode));
          }
          this.deps.setMsg('err', extra);
          return 'stop';
        }
        return 'continue';
      } catch (e) {
        if (this.deps.isCancelled()) {
          return 'stop';
        }
        this.deps.setMsg('err', e instanceof Error ? e.message : String(e));
        return 'stop';
      }
    };
    const first: string = await tick();
    if (first === 'stop') {
      this.deps.setBusy(false);
      return;
    }
    this.started = Date.now();
    this.stop();
    const schedule: () => void = (): void => {
      this.timer = setTimeout((): void => {
        void (async (): Promise<void> => {
          if (this.deps.isCancelled()) {
            this.deps.setBusy(false);
            return;
          }
          if (Date.now() - this.started > POLL_MAX_MS) {
            this.stop();
            this.deps.setBusy(false);
            this.deps.setMsg('err', t($r('app.string.at_ccli_poll_timeout')));
            return;
          }
          const result: string = await tick();
          if (result === 'stop') {
            this.deps.setBusy(false);
            return;
          }
          schedule();
        })();
      }, POLL_MS);
    };
    schedule();
  }
}
