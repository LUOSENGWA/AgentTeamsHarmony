/*
 * 技能页 · 上传/新建技能半模态（对齐 Web SkillCenterModals.tsx · UploadSkillModal）：
 * 模式由入口按钮决定（弹窗内不再切换）；目标团队选择器始终显示（L1=worker 团队去重，
 * L2=可见团队）；zip 选文件 / 新建 名称+描述+正文；脚注同 Web 文案。
 * 取消经 onClose 回壳，上传成功后经 onUploaded 回壳重拉目录与 Worker。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import {
  uploadTeamSkill, buildSkillZip, buildSkillMd, isValidSkillName, SkillUploadResult
} from '../../services/AtSkills';
import { pickSingleFile, removeTemp, PickedFile } from '../../services/AttachmentPicker';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { menuOptions } from '../../theme/MenuMaterial';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';

@Component
export struct SkillsUploadSheet {
  mode: string = 'zip';
  teamInit: string = '';
  conn: AtConnection | null = null;
  @Prop teamChoices: string[] = [];
  @Prop isDark: boolean = false;
  @State upMode: string = 'zip';
  @State upTeam: string = '';
  @State upFile: PickedFile | null = null;
  @State upSkillName: string = '';
  @State upDesc: string = '';
  @State upBody: string = '';
  @State upBusy: boolean = false;
  onClose: () => void = (): void => {};
  onUploaded: () => void = (): void => {};

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  aboutToAppear(): void {
    this.upMode = this.mode;
    this.upTeam = this.teamInit;
  }

  private async pickZip(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    const f: PickedFile | null = await pickSingleFile(ctx, ['zip']);
    if (f !== null) {
      this.upFile = f;
    }
  }

  private async doUpload(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.upBusy) {
      return;
    }
    const team: string = this.upTeam;
    if (team.length === 0) {
      this.toast(t($r('app.string.at_skills_pick_team')));
      return;
    }
    this.upBusy = true;
    let fileName: string = '';
    let bytes: Uint8Array | null = null;
    let tempPath: string = '';
    try {
      if (this.upMode === 'zip') {
        if (this.upFile === null) {
          this.toast(t($r('app.string.at_skills_pick_zip')));
          return;
        }
        const file: PickedFile = this.upFile;
        fileName = file.name;
        tempPath = file.path;
        const fd: fs.File = fs.openSync(file.path, fs.OpenMode.READ_ONLY);
        try {
          const stat: fs.Stat = fs.statSync(fd.fd);
          const buf: Uint8Array = new Uint8Array(stat.size);
          fs.readSync(fd.fd, buf.buffer);
          bytes = buf;
        } finally {
          fs.closeSync(fd);
        }
      } else {
        const name: string = this.upSkillName.trim();
        if (!isValidSkillName(name)) {
          this.toast(t($r('app.string.at_skills_name_invalid')));
          return;
        }
        const md: string = buildSkillMd(name, this.upDesc.trim(), this.upBody);
        bytes = buildSkillZip(md);
        fileName = `${name}.zip`;
      }
      const data: Uint8Array = bytes;
      const res: SkillUploadResult = await uploadTeamSkill(c, team, fileName, data);
      if (!res.ok) {
        this.toast(`${t($r('app.string.at_skills_upload_fail'))}：${res.failText}`);
        return;
      }
      const scan: string = res.scanStatus === 'pass' ? t($r('app.string.at_skills_scan_pass'))
        : res.scanStatus === 'warn' ? t($r('app.string.at_skills_scan_warn'))
          : res.scanStatus === 'skipped' ? t($r('app.string.at_skills_scan_skipped')) : '';
      const shown: string = res.name.length > 0 ? res.name : fileName;
      this.toast(tf($r('app.string.at_skills_uploaded'), shown, res.files, scan));
      this.onClose();
      this.onUploaded();
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      this.toast(`${t($r('app.string.at_skills_upload_fail'))}：${msg}`);
    } finally {
      this.upBusy = false;
      if (tempPath.length > 0) {
        removeTemp(tempPath);
      }
    }
  }

  private uploadTeamItems(): MenuElement[] {
    const out: MenuElement[] = [];
    const list: string[] = this.teamChoices;
    for (const name of list) {
      out.push({
        value: name,
        action: (): void => {
          this.upTeam = name;
        }
      });
    }
    return out;
  }

  build() {
    // 本组件自带本地状态与底部按钮（依赖 upBusy / doUpload）→ frame 下推组件内；
    // 外壳只经 moduleDialogOptions 传组件
    DialogFrame({
      title: this.upMode === 'zip' ? t($r('app.string.at_skills_upload_title_zip'))
        : t($r('app.string.at_skills_upload_title_new')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body();
      },
      actions: (): void => {
        this.actions();
      }
    })
  }

  @Builder
  body() {
    Column() {
      // 目标团队（Web 始终显示选择器；L1=worker 团队去重，L2=可见团队）
      Column() {
        Text(t($r('app.string.at_skills_team')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ bottom: 6 })
        // 无选中语义 → Row 壳 + bindMenu（菜单消费点击），不做按钮
        Row() {
          Text(this.upTeam.length > 0 ? this.upTeam : t($r('app.string.at_skills_team_placeholder')))
            .fontSize(UiTokens.fsBody)
            .fontColor(this.upTeam.length > 0
              ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Image($r('app.media.chevron_down'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .height(50)
        .padding({ left: 14, right: 14 })
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .bindMenu(this.uploadTeamItems(), menuOptions())
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .margin({ bottom: 16 })

      if (this.upMode === 'zip') {
        Column() {
          Text(t($r('app.string.at_skills_choose_file')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ bottom: 6 })
          // 行点击触发文件选择器（非选中语义）→ Row + onClick
          Row() {
            Text(this.upFile !== null ? this.upFile.name : t($r('app.string.at_skills_choose_file')))
              .fontSize(UiTokens.fsBody)
              .fontColor(this.upFile !== null
                ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .textAlign(TextAlign.Start)
          }
          .width('100%')
          .height(50)
          .padding({ left: 14, right: 14 })
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .onClick((): void => {
            void this.pickZip();
          })
        }
        .width('100%')
        .margin({ bottom: 16 })
      } else {
        Column() {
          TextInput({ placeholder: t($r('app.string.at_skills_name_ph')) })
            .type(InputType.Normal)
            .width('100%')
            .height(50)
            .fontSize(UiTokens.fsBody)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .onChange((v: string): void => {
              this.upSkillName = v;
            })
          TextInput({ placeholder: t($r('app.string.at_skills_desc_ph')) })
            .type(InputType.Normal)
            .width('100%')
            .height(50)
            .fontSize(UiTokens.fsBody)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .margin({ top: 10 })
            .onChange((v: string): void => {
              this.upDesc = v;
            })
          TextArea({ placeholder: t($r('app.string.at_skills_body_ph')) })
            .width('100%')
            .height(140)
            .fontSize(UiTokens.fsBody)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .margin({ top: 10 })
            .onChange((v: string): void => {
              this.upBody = v;
            })
        }
        .width('100%')
        .margin({ bottom: 8 })
      }

      Text(t($r('app.string.at_skills_upload_foot')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
  }

  @Builder
  actions() {
    Row() {
      Button(t($r('app.string.common_cancel')))
        .layoutWeight(1)
        .height(46)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.btn_gray_text'))
        .backgroundColor(Color.Transparent)
        .onClick((): void => {
          this.onClose();
        })
      Button(this.upBusy ? t($r('app.string.at_skills_uploading'))
        : t($r('app.string.at_skills_upload_btn')))
        .layoutWeight(1)
        .height(46)
        .margin({ left: 10 })
        .fontSize(UiTokens.fsBody)
        .fontColor(this.upBusy ? $r('app.color.btn_gray_text') : Color.White)
        .backgroundColor(this.upBusy ? $r('app.color.card_bg') : accentColor(this.isDark))
        .onClick((): void => {
          if (!this.upBusy) {
            void this.doUpload();
          }
        })
    }
    .width('100%')
  }
}
