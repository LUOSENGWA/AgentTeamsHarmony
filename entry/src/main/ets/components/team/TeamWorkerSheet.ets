/*
 * Standalone Worker creation form.
 *
 * Worker creation used to be reachable only through the team form's member rows,
 * which left no way to create a worker that does not belong to a team yet. This form
 * creates the CRD on its own: name, runtime, model and an optional SOUL. Assigning it
 * to a team stays a separate step (the team form's member rows), so the two concerns
 * do not have to happen in one commit.
 *
 * Built on `FieldSheet`, the same primitive the human onboarding form uses, so the
 * field rendering, validation display and save/close affordances are identical.
 */
import { t } from '../../services/I18n';
import { FieldSheet, FieldDef } from '../FieldSheet';
import { AtConnection } from '../../services/ConnectionStore';
import { createWorker, WorkerCreatePayload } from '../../services/AtTeam';
import { showToast } from '../PromptUtil';

// 7 值目录（与插件 WORKER_RUNTIME_OPTIONS 同源）；合法性由控制器 ValidRuntime 裁定
const RUNTIMES: string[] = ['qwenpaw', 'openclaw', 'hermes', 'deepseek-harness', 'openhuman', 'codex', 'pi'];

@Component
export struct TeamWorkerSheet {
  conn: AtConnection | null = null;
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};

  private defs(): FieldDef[] {
    const name: FieldDef = new FieldDef();
    name.name = 'name';
    name.label = t($r('app.string.common_name'));
    name.type = 'text';
    name.required = true;
    name.placeholder = 'worker-name';
    name.help = t($r('app.string.at_worker_field_name_help'));

    const runtime: FieldDef = new FieldDef();
    runtime.name = 'runtime';
    runtime.label = t($r('app.string.at_worker_field_runtime'));
    runtime.type = 'select';
    runtime.options = RUNTIMES;
    runtime.defText = 'qwenpaw';

    const model: FieldDef = new FieldDef();
    model.name = 'model';
    model.label = t($r('app.string.common_model'));
    model.type = 'text';
    model.placeholder = 'qwen3.6-27b-fp8';
    model.help = t($r('app.string.at_worker_field_model_help'));

    const soul: FieldDef = new FieldDef();
    soul.name = 'soul';
    soul.label = 'SOUL';
    soul.type = 'textarea';
    soul.maxLength = 20000;
    soul.help = t($r('app.string.at_worker_field_soul_help'));

    return [name, runtime, model, soul];
  }

  private async save(values: Record<string, Object>): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      showToast(this.getUIContext(), t($r('app.string.at_worker_no_conn')));
      throw new Error('no connection');
    }
    const p: WorkerCreatePayload = new WorkerCreatePayload();
    p.name = String(values['name'] ?? '');
    p.runtime = String(values['runtime'] ?? 'qwenpaw');
    p.model = String(values['model'] ?? '');
    p.soul = String(values['soul'] ?? '');
    const r = await createWorker(c, p);
    if (!r.ok) {
      showToast(this.getUIContext(), r.failText.length > 0
        ? r.failText : t($r('app.string.at_worker_create_failed')));
      throw new Error(r.failText);
    }
    showToast(this.getUIContext(), t($r('app.string.at_worker_create_done')));
    this.onSaved();
  }

  build() {
    FieldSheet({
      title: t($r('app.string.at_crd_new_worker')),
      defs: this.defs(),
      onSave: (values: Record<string, Object>): Promise<void> => this.save(values),
      onClose: (): void => {
        this.onClose();
      }
    })
  }
}
