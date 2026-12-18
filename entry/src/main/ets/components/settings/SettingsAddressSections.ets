/*
 * 设置页 · 地址/入口分区（自 pages/SettingsPage.ets 原样移出）：
 *   - SettingsEntrySection：统一入口开关 + 内网入口/外网入口双输入框（entry_url =
 *     内网入口、entry_url_wan = 外网入口）+ 说明 + http(s) 自动识别提示）；
 *   - SettingsFamilySection：单地址族（2 槽：内网/外网）的 IosGroup + 两个 AddrSlotView
 *     + SGLang 开关（fi=2）+ 矩阵地址缺失提示（fi=0）；
 *   - SettingsAddressModeSection：地址模式（自动/固定内网/固定外网）bindMenu。
 *
 * 状态归属：表单槽位 / entryMode / entryUrl / entryUrlWan / sglangEnabled / saving / validateShown
 * 仍由设置页壳持有；本文件只经 @Prop 收原始值、经回调把编辑意图上抛（页面统一 setSlotAt / setAuthType /
 * markDirty，沿用「整表重建换引用」）。槽位错误文案由页面壳预先算好（slotIssueText）传入，
 * 保证「点过保存后才展示行内校验」的既有口径不变。
 * 单地址槽输入仍走 components/settings/AddrSlotView（@Prop 同步单位，聚焦中的输入框不重建）。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { menuOptions } from '../../theme/MenuMaterial';
import { IosGroup, IosRow } from '../IosList';
import { AddrSlotView } from './AddrSlotView';
import { addressModeLabelText, familyTitleText } from '../../services/settings/settingsText';

// 统一入口（统一入口部署下一个 base URL 同时承载
// controller API <entry>/api/v1/... 与 Matrix <entry>/_matrix/...；
// 派生规则）：开关打开 = 只填一个入口，保存时由服务层派生
// Controller / Matrix 两族地址；关闭 = 下方分地址高级填法（旧行为不变）。
// 统一入口打开时，
// 除本卡片的双槽入口输入框 + 说明外，所有其它地址显示/输入都隐藏——分地址
// 两族 familySection(0)/(1) 不渲染（见页面壳 if），原先的 Controller/Matrix
// 派生回读两行也一并移除（只留说明交代派生规则）；SGLang / Higress 两族
// 与入口无关，保留。开关切换即隐藏/恢复（不等保存）；保存/校验/脏标记不变。
// 入口拆内网入口 + 外网入口
// 两个输入（至少一个非空；各自合法）；地址模式行（自动/固定内网/固定外网）按
// [内网, 外网] 槽位语义生效（固定内网=内网入口、固定外网=外网入口、槽空回退首个非空）。
@Component
export struct SettingsEntrySection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop entryMode: string = 'split';
  @Prop entryUrl: string = '';
  @Prop entryUrlWan: string = '';
  // http(s) 自动识别提示（空 = 不渲染）：设置页壳在失焦识别后传入；entryDetectSlot 指定挂哪个槽
  @Prop entryDetectHint: string = '';
  @Prop entryDetectSlot: number = 0;
  // 每入口地址鉴权（内网/外网各一槽；none/basic/bearer + 用户名/密钥 + stored + 行内错误）
  @Prop lanAuthType: string = 'none';
  @Prop lanAuthUser: string = '';
  @Prop lanAuthSecret: string = '';
  @Prop lanAuthStored: boolean = false;
  @Prop lanAuthErr: string = '';
  @Prop wanAuthType: string = 'none';
  @Prop wanAuthUser: string = '';
  @Prop wanAuthSecret: string = '';
  @Prop wanAuthStored: boolean = false;
  @Prop wanAuthErr: string = '';
  @Prop saving: boolean = false;
  onToggle: (on: boolean) => void = (on: boolean): void => {};
  onUrl: (v: string) => void = (v: string): void => {};
  onUrlWan: (v: string) => void = (v: string): void => {};
  // 入口输入失焦（slot：0=内网 1=外网）→ 页面壳做 http(s) 自动识别并回填
  onUrlBlur: (slot: number, v: string) => void = (slot: number, v: string): void => {};
  onLanAuthType: (type: string) => void = (type: string): void => {};
  onLanAuthUser: (v: string) => void = (v: string): void => {};
  onLanAuthSecret: (v: string) => void = (v: string): void => {};
  onWanAuthType: (type: string) => void = (type: string): void => {};
  onWanAuthUser: (v: string) => void = (v: string): void => {};
  onWanAuthSecret: (v: string) => void = (v: string): void => {};

  build() {
    IosGroup({ title: '' }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_settings_entry_title')),
        subtitle: t($r('app.string.at_settings_entry_subtitle')),
        hasSwitch: true,
        switchOn: this.entryMode === 'unified',
        onSwitch: (on: boolean): void => {
          this.onToggle(on);
        }
      })
      if (this.entryMode === 'unified') {
        // 占位值统一在 base/en string.json（at_settings_entry_lan_ph）维护
        // 复用 AddrSlotView（URL + 地址鉴权菜单 + 凭据输入 + 行内错误/提示）——与分地址槽同一套
        // 语义/文案：统一入口内/外网各支持 服务自身认证 / Basic / API Key
        Column({ space: 2 }) {
          AddrSlotView({
            si: 0,
            label: t($r('app.string.at_settings_entry_lan')),
            labelWidth: 64,
            placeholder: t($r('app.string.at_settings_entry_lan_ph')),
            url: this.entryUrl,
            authType: this.lanAuthType,
            user: this.lanAuthUser,
            secret: this.lanAuthSecret,
            stored: this.lanAuthStored,
            err: this.lanAuthErr,
            hint: this.entryDetectSlot === 0 ? this.entryDetectHint : '',
            busy: this.saving,
            onUrl: (v: string): void => {
              this.onUrl(v);
            },
            onUrlBlur: (v: string): void => {
              this.onUrlBlur(0, v);
            },
            onUser: (v: string): void => {
              this.onLanAuthUser(v);
            },
            onSecret: (v: string): void => {
              this.onLanAuthSecret(v);
            },
            onTypePick: (type: string): void => {
              this.onLanAuthType(type);
            }
          })
          AddrSlotView({
            si: 1,
            label: t($r('app.string.at_settings_entry_wan')),
            labelWidth: 64,
            placeholder: t($r('app.string.at_settings_entry_wan_ph')),
            url: this.entryUrlWan,
            authType: this.wanAuthType,
            user: this.wanAuthUser,
            secret: this.wanAuthSecret,
            stored: this.wanAuthStored,
            err: this.wanAuthErr,
            hint: this.entryDetectSlot === 1 ? this.entryDetectHint : '',
            busy: this.saving,
            onUrl: (v: string): void => {
              this.onUrlWan(v);
            },
            onUrlBlur: (v: string): void => {
              this.onUrlBlur(1, v);
            },
            onUser: (v: string): void => {
              this.onWanAuthUser(v);
            },
            onSecret: (v: string): void => {
              this.onWanAuthSecret(v);
            },
            onTypePick: (type: string): void => {
              this.onWanAuthType(type);
            }
          })
          Text(t($r('app.string.at_settings_entry_hint')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .lineHeight(18)
            .wordBreak(WordBreak.BREAK_ALL)
            .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, bottom: 12 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .backgroundColor($r('app.color.card_surface'))
      }
    }
  }
}
// 单地址族（2 槽）。原为页面壳 @Builder familySection(fi)：读页面 @State 后传 AddrSlotView；
// 现改自定义组件（@Prop 原始字段 + 回调），状态同步仍以「设置页 @State → 子组件 @Prop」为单位。
@Component
export struct SettingsFamilySection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  // 族索引（常量：0 Matrix / 1 Controller / 2 SGLang / 3 Higress）
  fi: number = 0;
  @Prop sglangEnabled: boolean = false;
  @Prop validateShown: boolean = false;
  @Prop saving: boolean = false;
  @Prop url0: string = '';
  @Prop type0: string = 'none';
  @Prop user0: string = '';
  @Prop secret0: string = '';
  @Prop stored0: boolean = false;
  @Prop err0: string = '';
  @Prop hint0: string = '';
  @Prop url1: string = '';
  @Prop type1: string = 'none';
  @Prop user1: string = '';
  @Prop secret1: string = '';
  @Prop stored1: boolean = false;
  @Prop err1: string = '';
  @Prop hint1: string = '';
  // 字段编辑：index = formSlots 下标（fi*2 / fi*2+1），field = url|user|secret
  onField: (index: number, field: string, value: string) => void = (index: number, field: string, value: string): void => {};
  onType: (index: number, type: string) => void = (index: number, type: string): void => {};
  onSglang: (on: boolean) => void = (on: boolean): void => {};
  // 地址槽输入失焦（index = formSlots 下标）→ 页面壳做 http(s) 自动识别并回填
  onUrlBlur: (index: number, value: string) => void = (index: number, value: string): void => {};

  build() {
    IosGroup({ title: familyTitleText(this.fi) }) {
      if (this.fi === 2) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_settings_sglang_enable')),
          hasSwitch: true,
          switchOn: this.sglangEnabled,
          onSwitch: (on: boolean): void => {
            this.onSglang(on);
          }
        })
      }
      if (this.fi === 0 && this.validateShown && this.url0.trim().length === 0 && this.url1.trim().length === 0) {
        Text(t($r('app.string.at_settings_v_err_matrix_required')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 8 })
          .backgroundColor($r('app.color.card_surface'))
          .wordBreak(WordBreak.BREAK_ALL)
      }
      Column() {
        AddrSlotView({
          si: 0,
          url: this.url0,
          authType: this.type0,
          user: this.user0,
          secret: this.secret0,
          stored: this.stored0,
          err: this.err0,
          hint: this.hint0,
          busy: this.saving,
          onUrl: (v: string): void => {
            this.onField(this.fi * 2, 'url', v);
          },
          onUser: (v: string): void => {
            this.onField(this.fi * 2, 'user', v);
          },
          onSecret: (v: string): void => {
            this.onField(this.fi * 2, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.onType(this.fi * 2, type);
          },
          onUrlBlur: (v: string): void => {
            this.onUrlBlur(this.fi * 2, v);
          }
        })
        AddrSlotView({
          si: 1,
          url: this.url1,
          authType: this.type1,
          user: this.user1,
          secret: this.secret1,
          stored: this.stored1,
          err: this.err1,
          hint: this.hint1,
          busy: this.saving,
          onUrl: (v: string): void => {
            this.onField(this.fi * 2 + 1, 'url', v);
          },
          onUser: (v: string): void => {
            this.onField(this.fi * 2 + 1, 'user', v);
          },
          onSecret: (v: string): void => {
            this.onField(this.fi * 2 + 1, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.onType(this.fi * 2 + 1, type);
          },
          onUrlBlur: (v: string): void => {
            this.onUrlBlur(this.fi * 2 + 1, v);
          }
        })
      }
      .width('100%')
      .backgroundColor($r('app.color.card_surface'))
    }
  }
}

// 地址模式（自动/固定内网/固定外网）：行点击 bindMenu → doQuickAddressMode（页面壳写盘）
@Component
export struct SettingsAddressModeSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop addressMode: string = 'auto';
  onPick: (mode: string) => void = (mode: string): void => {};

  private addressModeMenu(): MenuElement[] {
    const out: MenuElement[] = [];
    const modes: string[] = ['auto', 'lan', 'wan'];
    const labels: Resource[] = [
      $r('app.string.at_settings_addrmode_auto'),
      $r('app.string.at_settings_addrmode_lan'),
      $r('app.string.at_settings_addrmode_wan')
    ];
    for (let i = 0; i < modes.length; i++) {
      const m: string = modes[i];
      const lb: Resource = labels[i];
      out.push({
        value: t(lb),
        action: (): void => {
          this.onPick(m);
        }
      });
    }
    return out;
  }

  build() {
    // 地址模式
    IosGroup({ title: t($r('app.string.at_settings_addrmode_title')) }) {
      Row() {
        Text(addressModeLabelText(this.addressMode))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        Image($r('app.media.chevron_right'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .constraintSize({ minHeight: 60 })
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
      .backgroundColor($r('app.color.card_surface'))
      .bindMenu(this.addressModeMenu(), menuOptions())
      Text(t($r('app.string.at_settings_addrmode_hint')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, bottom: 10 })
        .margin({ top: 4 })
    }
  }
}
