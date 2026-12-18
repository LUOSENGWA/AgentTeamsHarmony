/*
 * 千锻（Millforge）—— 注入 tab：worker SOUL 注入 + 技能包上传 + 模板编译说明卡。
 *
 * 控制器写面契约（回写一律先读后合并）：
 *   GET  /teams/{name}      当前团队 roster（选人列表）
 *   GET  /workers/{name}    现有 soul（编辑器预填）与 skills（追加前基线）
 *   PUT  /workers/{name}    只发 soul 键（服务端非空才覆盖语义，model/skills/env 不动）
 *   POST /skills            技能包上传（scope=team；zip 必须恰好一个顶层目录，
 *                           目录名 == SKILL.md frontmatter name，name 规则
 *                           ^[a-z0-9][a-z0-9-]{0,63}$）
 *
 * 技能追加：整数组替换语义（hasSkills=true）→ 先读现有 skills、去重合并后再写，
 * 防止覆盖其它已挂技能。逐项失败如实回报（状态行 + toast），不吞错。
 * 模板/行业域编译注入跑在工作台插件 Python 后端，控制器侧无此能力——
 * 本 tab 只给说明卡，不造按钮。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { CONN_STORE_EVENT } from '../../services/AppEvents';
import { t, tf } from '../../services/I18n';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import { PickedFile, pickSingleFile, removeTemp } from '../../services/AttachmentPicker';
import { SkillUploadResult, uploadTeamSkill } from '../../services/AtSkills';
import { utf8FromBytes, utf8ToBytes } from '../../services/local/AtLocalCore';
import {
  fetchMfxWorkerRoster, fetchMfxWorkerSoul, applyMfxWorkerSoul,
  mfxSkillNameFromMd, mfxSkillNameOk, mergeMfxSkills
} from '../../services/AtMillforge';
import { fetchWorkerAssignedSkills } from '../../services/team/teamDetail';
import { updateWorker } from '../../services/team/teamMutate';
import { TeamMutResult, WorkerUpdatePayload } from '../../services/team/teamTypes';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';

// ---------- 技能包 .md → stored zip（单条目 {name}/SKILL.md）──────────
// 控制器契约要求 zip 恰好一个顶层技能目录且目录名与 SKILL.md frontmatter
// name 一致（根级单文件形态不满足）；布局与 AtSkills 的 stored zip 相同
// （局部头 30 + 中央目录 46 + EOCD 22，方法 0 无压缩），仅条目名带目录前缀。

let mfxCrcTable: Uint32Array | null = null;

function mfxCrcTableOf(): Uint32Array {
  if (mfxCrcTable !== null) {
    return mfxCrcTable;
  }
  const table: Uint32Array = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c: number = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) === 1 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  mfxCrcTable = table;
  return table;
}

function mfxCrc32Of(bytes: Uint8Array): number {
  const table: Uint32Array = mfxCrcTableOf();
  let c: number = 0xFFFFFFFF;
  for (let i = 0; i < bytes.length; i++) {
    c = table[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) >>> 0;
}

function mfxU16le(buf: Uint8Array, at: number, v: number): void {
  buf[at] = v & 0xFF;
  buf[at + 1] = (v >>> 8) & 0xFF;
}

function mfxU32le(buf: Uint8Array, at: number, v: number): void {
  buf[at] = v & 0xFF;
  buf[at + 1] = (v >>> 8) & 0xFF;
  buf[at + 2] = (v >>> 16) & 0xFF;
  buf[at + 3] = (v >>> 24) & 0xFF;
}

function buildMfxSkillZip(name: string, skillMd: string): Uint8Array {
  const data: Uint8Array = utf8ToBytes(skillMd);
  const entryName: string = `${name}/SKILL.md`;
  const nameBytes: Uint8Array = utf8ToBytes(entryName);
  const crc: number = mfxCrc32Of(data);
  // 局部文件头 30 + 名 + 数据 + 中央目录 46 + 名 + EOCD 22
  const total: number = 30 + nameBytes.length + data.length + 46 + nameBytes.length + 22;
  const out: Uint8Array = new Uint8Array(total);
  let p: number = 0;
  // 局部文件头（方法 0 = stored）
  mfxU32le(out, p, 0x04034B50);
  mfxU16le(out, p + 4, 20);
  mfxU16le(out, p + 6, 0x0800);
  mfxU16le(out, p + 8, 0);
  mfxU16le(out, p + 10, 0);
  mfxU16le(out, p + 12, 0);
  mfxU32le(out, p + 14, crc);
  mfxU32le(out, p + 18, data.length);
  mfxU32le(out, p + 22, data.length);
  mfxU16le(out, p + 26, nameBytes.length);
  mfxU16le(out, p + 28, 0);
  p += 30;
  out.set(nameBytes, p);
  p += nameBytes.length;
  out.set(data, p);
  p += data.length;
  // 中央目录
  mfxU32le(out, p, 0x02014B50);
  mfxU16le(out, p + 4, 20);
  mfxU16le(out, p + 6, 20);
  mfxU16le(out, p + 8, 0x0800);
  mfxU16le(out, p + 10, 0);
  mfxU16le(out, p + 12, 0);
  mfxU16le(out, p + 14, 0);
  mfxU32le(out, p + 16, crc);
  mfxU32le(out, p + 20, data.length);
  mfxU32le(out, p + 24, data.length);
  mfxU16le(out, p + 28, nameBytes.length);
  for (let i = 0; i < 12; i++) {
    out[p + 30 + i] = 0;
  }
  mfxU32le(out, p + 42, 0);
  p += 46;
  out.set(nameBytes, p);
  p += nameBytes.length;
  // EOCD
  mfxU32le(out, p, 0x06054B50);
  mfxU16le(out, p + 4, 0);
  mfxU16le(out, p + 6, 0);
  mfxU16le(out, p + 8, 1);
  mfxU16le(out, p + 10, 1);
  const cdSize: number = 46 + nameBytes.length;
  mfxU32le(out, p + 12, cdSize);
  mfxU32le(out, p + 16, 30 + nameBytes.length + data.length);
  mfxU16le(out, p + 20, 0);
  return out;
}

@Component
export struct MillforgeInjectTab {
  team: string = '';
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  conn: AtConnection | null = null;

  // roster（选人列表；连接变化重载）
  @State roster: string[] = [];
  @State rosterLoading: boolean = false;
  @State rosterError: string = '';

  // SOUL 注入
  @State soulWorker: string = '';
  @State soulText: string = '';
  @State soulLoading: boolean = false;
  @State soulError: string = '';
  @State soulBusy: boolean = false;

  // 技能包上传 + 追加到 worker
  @State skillBusy: boolean = false;
  @State skillMsg: string = '';
  @State skillErr: boolean = false;
  @State skillOkName: string = '';
  @State attachWorker: string = '';
  @State attachBusy: boolean = false;
  @State attachMsg: string = '';
  @State attachErr: boolean = false;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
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
    if (this.conn === null) {
      return;
    }
    void this.loadRoster();
  }

  // 当前团队 roster（读面失败 = 错误行 + 重试）
  private async loadRoster(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    if (this.roster.length === 0) {
      this.rosterLoading = true;
    }
    try {
      this.roster = await fetchMfxWorkerRoster(c, this.team);
      this.rosterError = '';
    } catch (e) {
      this.rosterError = describeAtError('', e instanceof Error ? e : new Error(String(e)));
    }
    this.rosterLoading = false;
  }

  // ── SOUL 注入 ─────────────────────────────────────────────────────

  private soulSelectedIndex(): number {
    const i: number = this.roster.indexOf(this.soulWorker);
    return i >= 0 ? i : 0;
  }

  // 选人 = 拉该 worker 现有 soul 预填（编辑器内容即合并结果：
  // PUT 只带 soul 键，服务端非空才覆盖，其它字段不动）
  private onSoulWorkerPick(index: number): void {
    if (index < 0 || index >= this.roster.length) {
      return;
    }
    this.soulWorker = this.roster[index];
    this.soulError = '';
    void this.loadSoul(this.soulWorker);
  }

  private async loadSoul(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.soulLoading = true;
    try {
      this.soulText = await fetchMfxWorkerSoul(c, name);
      this.soulError = '';
    } catch (e) {
      this.soulText = '';
      this.soulError = describeAtError('', e instanceof Error ? e : new Error(String(e)));
    }
    this.soulLoading = false;
  }

  private async doApplySoul(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.soulBusy || this.soulWorker.length === 0) {
      return;
    }
    this.soulBusy = true;
    const r: TeamMutResult = await applyMfxWorkerSoul(c, this.soulWorker, this.soulText);
    this.soulBusy = false;
    if (r.ok) {
      this.toast(t($r('app.string.at_millforge_inject_soul_applied')));
    } else {
      this.toast(tf($r('app.string.at_millforge_inject_soul_fail'), r.failText));
    }
  }

  // ── 技能包上传（.md 解析后自建 zip / .zip 直读字节）────────────────

  private readTextFile(path: string): string {
    const f: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const st: fs.Stat = fs.statSync(f.fd);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      fs.readSync(f.fd, buf);
      return utf8FromBytes(buf);
    } finally {
      fs.closeSync(f);
    }
  }

  private readFileBytes(path: string): Uint8Array {
    const f: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const st: fs.Stat = fs.statSync(f.fd);
      const buf: Uint8Array = new Uint8Array(st.size);
      fs.readSync(f.fd, buf.buffer);
      return buf;
    } finally {
      fs.closeSync(f);
    }
  }

  // 上传结果如实落状态行：成功给技能名（供追加选择），失败透出控制器 detail
  private applyUploadResult(res: SkillUploadResult): void {
    if (res.ok) {
      this.skillOkName = res.name;
      this.skillErr = false;
      this.skillMsg = tf($r('app.string.at_millforge_inject_skill_done'),
        res.name.length > 0 ? res.name : '·');
    } else {
      this.skillOkName = '';
      this.attachWorker = '';
      this.attachMsg = '';
      this.skillErr = true;
      this.skillMsg = tf($r('app.string.at_millforge_inject_skill_fail'), res.failText);
    }
  }

  private async pickSkillFile(ctx: common.UIAbilityContext): Promise<PickedFile | null> {
    try {
      return await pickSingleFile(ctx, ['.md', '.zip']);
    } catch (e) {
      this.skillErr = true;
      this.skillMsg = describeAtError('', e instanceof Error ? e : new Error(String(e)));
      return null;
    }
  }

  private async doPickSkill(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.skillBusy) {
      return;
    }
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    const picked: PickedFile | null = await this.pickSkillFile(ctx);
    if (picked === null) {
      return;
    }
    this.skillBusy = true;
    this.skillMsg = t($r('app.string.at_millforge_inject_skill_uploading'));
    this.skillErr = false;
    this.skillOkName = '';
    try {
      if (picked.name.toLowerCase().endsWith('.md')) {
        const md: string = this.readTextFile(picked.path);
        const name: string = mfxSkillNameFromMd(md);
        if (name.length === 0) {
          this.skillErr = true;
          this.skillMsg = t($r('app.string.at_millforge_inject_skill_no_name'));
        } else if (!mfxSkillNameOk(name)) {
          this.skillErr = true;
          this.skillMsg = tf($r('app.string.at_millforge_inject_skill_name_invalid'), name);
        } else {
          this.applyUploadResult(await uploadTeamSkill(c, this.team,
            `${name}.zip`, buildMfxSkillZip(name, md)));
        }
      } else {
        this.applyUploadResult(await uploadTeamSkill(c, this.team, picked.name,
          this.readFileBytes(picked.path)));
      }
    } catch (e) {
      this.skillErr = true;
      this.skillMsg = describeAtError('', e instanceof Error ? e : new Error(String(e)));
    } finally {
      removeTemp(picked.path);
      this.skillBusy = false;
    }
  }

  // ── 技能追加到 worker（先读后合并：整数组替换语义）─────────────────

  private attachSelectedIndex(): number {
    const i: number = this.roster.indexOf(this.attachWorker);
    return i >= 0 ? i : 0;
  }

  private onAttachWorkerPick(index: number): void {
    if (index < 0 || index >= this.roster.length) {
      return;
    }
    this.attachWorker = this.roster[index];
    this.attachMsg = '';
  }

  private async doAttachSkill(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.attachBusy || this.attachWorker.length === 0
      || this.skillOkName.length === 0) {
      return;
    }
    this.attachBusy = true;
    this.attachMsg = '';
    this.attachErr = false;
    try {
      const existing: string[] = await fetchWorkerAssignedSkills(c, this.attachWorker);
      const merged: string[] = mergeMfxSkills(existing, this.skillOkName);
      if (merged.length === existing.length) {
        // 已挂过该技能 = 幂等，不再写
        this.attachMsg = tf($r('app.string.at_millforge_inject_skill_attached'), this.attachWorker);
      } else {
        const p: WorkerUpdatePayload = new WorkerUpdatePayload();
        p.hasSkills = true;
        p.skills = merged;
        const r: TeamMutResult = await updateWorker(c, this.attachWorker, p);
        if (r.ok) {
          this.attachMsg = tf($r('app.string.at_millforge_inject_skill_attached'), this.attachWorker);
        } else {
          this.attachErr = true;
          this.attachMsg = tf($r('app.string.at_millforge_inject_skill_attach_fail'),
            this.attachWorker, r.failText);
        }
      }
    } catch (e) {
      this.attachErr = true;
      this.attachMsg = tf($r('app.string.at_millforge_inject_skill_attach_fail'),
        this.attachWorker, describeAtError('', e instanceof Error ? e : new Error(String(e))));
    }
    this.attachBusy = false;
  }

  // ── UI ────────────────────────────────────────────────────────────

  @Builder
  soulCard() {
    Column() {
      Text(t($r('app.string.at_millforge_inject_soul')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      Text(t($r('app.string.at_millforge_inject_soul_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 2 })
        .wordBreak(WordBreak.BREAK_ALL)
      if (this.rosterLoading && this.roster.length === 0) {
        Text(t($r('app.string.at_millforge_inject_roster_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 12 })
      } else if (this.rosterError.length > 0 && this.roster.length === 0) {
        Text(this.rosterError)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 12 })
          .wordBreak(WordBreak.BREAK_ALL)
        Row() {
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
        }
        .height(36)
        .padding({ left: 14, right: 14 })
        .borderRadius(18)
        .backgroundColor(accentColor(this.isDark))
        .margin({ top: 8 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          void this.loadRoster();
        })
      } else if (this.roster.length === 0) {
        Text(t($r('app.string.at_millforge_inject_no_worker')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 12 })
      } else {
        Select(this.roster.map((w: string): SelectOption => {
          const so: SelectOption = { value: w };
          return so;
        }))
          .value(this.soulWorker.length > 0 ? this.soulWorker
            : t($r('app.string.at_millforge_inject_worker_ph')))
          .selected(this.soulSelectedIndex())
          .onSelect((index: number, _v: string): void => {
            this.onSoulWorkerPick(index);
          })
          .width('100%')
          .height(40)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(10)
          .margin({ top: 12 })
        if (this.soulLoading) {
          Text(t($r('app.string.at_millforge_inject_soul_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: 10 })
        } else {
          TextArea({ text: this.soulText, placeholder: t($r('app.string.at_millforge_inject_soul_ph')) })
            .onChange((v: string): void => {
              this.soulText = v;
            })
            .width('100%')
            .height(160)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.input_text'))
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .padding(12)
            .margin({ top: 10 })
            .enabled(this.soulWorker.length > 0)
        }
        if (this.soulError.length > 0) {
          Text(this.soulError)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .margin({ top: 6 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        Row() {
          Button(this.soulBusy ? t($r('app.string.at_millforge_inject_soul_applying'))
            : t($r('app.string.at_millforge_inject_soul_apply')))
            .fontSize(UiTokens.fsChip)
            .height(36)
            .padding({ left: 18, right: 18 })
            .borderRadius(18)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .stateEffect(false)
            .enabled(this.soulWorker.length > 0 && !this.soulBusy)
            .onClick((): void => {
              void this.doApplySoul();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .margin({ top: 10 })
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  skillCard() {
    Column() {
      Text(t($r('app.string.at_millforge_inject_skill')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      Text(t($r('app.string.at_millforge_inject_skill_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 2 })
        .wordBreak(WordBreak.BREAK_ALL)
      Button(this.skillBusy ? t($r('app.string.at_millforge_inject_skill_uploading'))
        : t($r('app.string.at_millforge_inject_skill_pick')))
        .fontSize(UiTokens.fsChip)
        .height(36)
        .padding({ left: 18, right: 18 })
        .borderRadius(18)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .stateEffect(false)
        .enabled(!this.skillBusy)
        .margin({ top: 12 })
        .onClick((): void => {
          void this.doPickSkill();
        })
      if (this.skillMsg.length > 0) {
        Text(this.skillMsg)
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.skillErr ? $r('app.color.status_error') : $r('app.color.status_success'))
          .width('100%')
          .margin({ top: 10 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.skillOkName.length > 0 && this.roster.length > 0) {
        Row() {
          Select(this.roster.map((w: string): SelectOption => {
            const so: SelectOption = { value: w };
            return so;
          }))
            .value(this.attachWorker.length > 0 ? this.attachWorker
              : t($r('app.string.at_millforge_inject_worker_ph')))
            .selected(this.attachSelectedIndex())
            .onSelect((index: number, _v: string): void => {
              this.onAttachWorkerPick(index);
            })
            .layoutWeight(1)
            .height(40)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(10)
          Button(t($r('app.string.at_millforge_inject_skill_attach')))
            .fontSize(UiTokens.fsChip)
            .height(40)
            .padding({ left: 14, right: 14 })
            .borderRadius(20)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .stateEffect(false)
            .enabled(this.attachWorker.length > 0 && !this.attachBusy)
            .margin({ left: 8 })
            .onClick((): void => {
              void this.doAttachSkill();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 10 })
        if (this.attachMsg.length > 0) {
          Text(this.attachMsg)
            .fontSize(UiTokens.fsCaption)
            .fontColor(this.attachErr ? $r('app.color.status_error') : $r('app.color.status_success'))
            .width('100%')
            .margin({ top: 8 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }

  // 模板编译说明卡：能力在插件 Python 后端，控制器侧无此路径——只说明不造按钮
  @Builder
  templateCard() {
    Column() {
      Text(t($r('app.string.at_millforge_inject_template')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      Text(t($r('app.string.at_millforge_inject_template_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 2 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }

  build() {
    Column() {
      if (this.conn === null) {
        Text(t($r('app.string.at_worker_no_conn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 48 })
      } else {
        this.soulCard()
        this.skillCard()
        this.templateCard()
      }
    }
    .width('100%')
    .padding({ top: 4 })
  }
}
