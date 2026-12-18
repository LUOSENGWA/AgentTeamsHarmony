/*
 * AgentTeams 团队工作台（鸿蒙版）· 入口 Ability
 * 折叠屏旋转口径（官方 faqs-arkui-362）：module.json5 声明 unspecified（不静态锁方向），
 * 窄态（折叠/二轴折叠）= 手机形态 → 锁竖屏；展开/半折叠/双轴展开 = 平板形态 → 自由旋转。
 * 窗口底色 = 页面底色：底部悬浮页签栏周围、手势条一带、屏幕两侧这些"没有组件覆盖"的区域
 * 露的是窗口底色（默认黑），组件级 backgroundColor 只覆盖自身区域，故在窗口层面统一设一次。
 */

import { AbilityConstant, Configuration, ConfigurationConstant, common, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, ColorMetrics, display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { initI18n } from '../services/I18n';
import { subscribeLive, setForeground as liveSetForeground } from '../services/AtLive';
import { subscribeNotify, rememberColdWant, handleWantParams } from '../services/AtNotify';
import { wsSetForeground } from '../services/AtWorkerSession';
import { atPollerSetForeground } from '../services/AtPoller';
import { initCoreContext } from '../services/local/AtLocalCore';
import { startBgTickers } from '../services/local/AtLocalOps';
import { dbInit } from '../services/db/AtDb';
import { atcStartupHousekeeping } from '../services/cache/cacheStore';
import {
  migrateLegacyAccountsAtStartup,
  runSecurityMigration
} from '../services/security/SecurityMigration';
import { ThemeManager } from '../theme/ThemeManager';
import { UiTokens } from '../theme/UiTokens';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  // 折叠态监听器（仅折叠屏注册）：窗口销毁时按引用注销
  private foldListener: ((s: display.FoldStatus) => void) | null = null;
  // 避让区监听（官方 imm-03/imm-04：getWindowAvoidArea 只给初始快照，避让区随窗口模式
  // 切换/旋转/折叠态变化动态改变，必须 on('avoidAreaChange') 实时更新，否则内容重叠）
  private avoidWin: window.Window | null = null;
  private avoidListener: ((data: window.AvoidAreaOptions) => void) | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    initI18n(this.context);
    // 实时层（同步引擎事件总线）：订阅引擎广播 → 页面总线 / 前台通知卡片
    subscribeLive();
    // 系统通知通道：存 context + 加载已通知基线 + 权限检查
    subscribeNotify(this.context as common.UIAbilityContext);
    // 冷启动通知深链先暂存（此时 Index 未订阅），Index 落页后 drainColdWant 消费
    rememberColdWant(want.parameters);
    // 本地核心同一 context：配置持久化 / 同步引擎 / 沙箱临时文件（gzip 解压）均经 getCoreContext 取用，
    // 漏注入则 sync 长轮询恒空转、/auth-status 恒报未配置
    initCoreContext(this.context as common.UIAbilityContext);
    // 安全迁移：先清旧明文 prefs/无作用域旧键（幂等），再开加密 RDB（AtDb 内部先删
    // 旧明文库再建 atcache_v2）；并顺带触发旧明文账号文档迁移（v1 → v2+vault）。
    // 迁移失败不阻断启动（下次启动重试；缓存可重取）。
    const afterSecurityMigration = (): void => {
      // 本地缓存库开库（幂等；失败降级纯网络——AtCacheStore facade 全 no-op，不阻启动）
      void dbInit(this.context);
      // 统一缓存启动后存储控制（每类保留上限 pruneAll 低优先级
      // fire-and-forget，不阻启动；与上面的媒体扫同一纪律，入口只加调用）。
      // 放在迁移之后：避免与 deletePreferences('atc') 并发调用 prefs。
      atcStartupHousekeeping();
      void migrateLegacyAccountsAtStartup();
    };
    void runSecurityMigration(this.context as common.UIAbilityContext).then((): void => {
      afterSecurityMigration();
    }).catch((e: Error): void => {
      hilog.error(DOMAIN, 'atTag', 'security migration failed (will retry next launch): %{public}s',
        JSON.stringify(e));
      afterSecurityMigration();
    });
    // 后台 30s 聚合 ticker（等价插件 register_startup_hook 起 BgTicker.start）
    startBgTickers();
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'atTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    // 外观模式（跟随系统/浅色/深色）：恢复持久化选择并应用（默认跟随系统 = NOT_SET，与上面兜底一致）。
    // 异步读 prefs 后立即应用；读失败/无持久化值回落跟随系统（保持既有行为）。
    void ThemeManager.get().load(this.context as common.UIAbilityContext).then((): void => {
      ThemeManager.get().applyColorMode(this.context as common.UIAbilityContext);
    }).catch((e: Error): void => {
      hilog.error(DOMAIN, 'atTag', 'Theme load failed, keep system colorMode. Cause: %{public}s',
        JSON.stringify(e));
    });
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onDestroy');
  }

  // 窗口形态切换（平板↔电脑模式）/ 旋转 / 折叠开合均走「同实例重排」：onConfigurationUpdate
  // 覆写只写 atColorMode（运行时主题写入点），不在配置变化时重建 windowStage / 根页面
  // —— 布局跟随由页面 onAreaChange + 下方 avoidAreaChange 驱动的 UiTokens 动态 inset 完成。
  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onWindowStageCreate');

    // 用 ColorMetrics.resourceColor 直接吃资源（随深浅色/限定词目录解析，不用手工取色值）
    try {
      const mainWindow: window.Window = windowStage.getMainWindowSync();
      mainWindow.setWindowBackgroundColor(ColorMetrics.resourceColor($r('app.color.page_bg')));
    } catch (err) {
      hilog.error(DOMAIN, 'atTag', 'Failed to set window background. Cause: %{public}s', JSON.stringify(err));
    }

    // 避让区动态化（官方 imm-03 步骤 2+3）：读初始快照 + 注册 avoidAreaChange 实时刷新
    // UiTokens 二级页 inset（状态栏 / 手势条高度随窗口模式切换、旋转、折叠态变化）
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      const uiCtx: UIContext = win.getUIContext();
      this.refreshAvoidInsets(win, uiCtx);
      const cb = (data: window.AvoidAreaOptions): void => {
        if (data.type === window.AvoidAreaType.TYPE_SYSTEM
          || data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          this.refreshAvoidInsets(win, uiCtx);
        }
      };
      this.avoidWin = win;
      this.avoidListener = cb;
      win.on('avoidAreaChange', cb);
    } catch (err) {
      hilog.error(DOMAIN, 'atTag', 'Failed to init avoid area insets. Cause: %{public}s',
        JSON.stringify(err));
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'atTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'atTag', 'Succeeded in loading the content.');
    });

    // 仅对折叠屏生效——普通手机 getFoldStatus 恒为 UNKNOWN，保持原有自由方向行为
    if (this.isFoldableDevice()) {
      windowStage.getMainWindow().then((win: window.Window): void => {
        this.applyFoldOrientation(win);
        const cb = (s: display.FoldStatus): void => this.applyFoldOrientation(win);
        this.foldListener = cb;
        display.on('foldStatusChange', cb);
      }).catch((err: BusinessError): void => {
        hilog.error(DOMAIN, 'atTag', 'getMainWindow failed. Cause: %{public}s', JSON.stringify(err));
      });
    }
  }

  // 折叠屏判定（官方 faqs-arkui-340）：isFoldable() 对仅外屏辅助显示的竖向折叠机
  // （HUAWEI Pocket 2）返回 false → 以折叠态非 UNKNOWN 兜底
  private isFoldableDevice(): boolean {
    try {
      return display.isFoldable() || display.getFoldStatus() !== display.FoldStatus.FOLD_STATUS_UNKNOWN;
    } catch (e) {
      return false;
    }
  }

  private applyFoldOrientation(win: window.Window): void {
    try {
      const status: display.FoldStatus = display.getFoldStatus();
      if (status === display.FoldStatus.FOLD_STATUS_UNKNOWN) {
        return;
      }
      const narrow: boolean = status === display.FoldStatus.FOLD_STATUS_FOLDED
        || status === display.FoldStatus.FOLD_STATUS_FOLDED_WITH_SECOND_HALF_FOLDED;
      win.setPreferredOrientation(
        narrow ? window.Orientation.PORTRAIT : window.Orientation.AUTO_ROTATION,
        (err: BusinessError): void => {
          hilog.error(DOMAIN, 'atTag', 'setPreferredOrientation failed. Cause: %{public}s',
            JSON.stringify(err));
        });
    } catch (err) {
      hilog.error(DOMAIN, 'atTag', 'applyFoldOrientation failed. Cause: %{public}s', JSON.stringify(err));
    }
  }

  // 避让区（px）→ UiTokens 二级页 inset（vp）。避让区单位为 px，换算走 UIContext.px2vp
  //（不手工除密度）。top = 状态栏高 + 67（二级页栏体 56 + 呼吸 11，与 UiTokens 初值
  // 106 = 39 + 56 + 11 同构成）；bottom = 导航指示器（手势条）高，无手势条形态为 0。
  private refreshAvoidInsets(win: window.Window, uiCtx: UIContext): void {
    try {
      const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      UiTokens.setInsets(uiCtx.px2vp(sys.topRect.height) + 67, uiCtx.px2vp(nav.bottomRect.height));
    } catch (err) {
      hilog.error(DOMAIN, 'atTag', 'refreshAvoidInsets failed. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onWindowStageDestroy');
    if (this.foldListener !== null) {
      display.off('foldStatusChange', this.foldListener);
      this.foldListener = null;
    }
    if (this.avoidWin !== null && this.avoidListener !== null) {
      this.avoidWin.off('avoidAreaChange', this.avoidListener);
      this.avoidWin = null;
      this.avoidListener = null;
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    // 运行时 atColorMode 唯一写入点：struct 层同名方法不在 ArkUI 生命周期内（死代码）。
    // 覆盖：系统深浅色切换（含后台切换回前台补发）+ 应用级外观模式 setColorMode。
    AppStorage.set('atColorMode', newConfig.colorMode);
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onForeground');
    liveSetForeground(true);
    wsSetForeground(true);
    atPollerSetForeground(true);
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'atTag', '%{public}s', 'Ability onBackground');
    liveSetForeground(false);
    wsSetForeground(false);
    atPollerSetForeground(false);
  }

  // 前台点系统通知（含 actionButton / 快速回复输入框）不重建实例，want 参数经此回传
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'atTag', 'Ability onNewWant');
    handleWantParams(want.parameters);
  }
}
