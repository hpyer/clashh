import { showClashToast, showClashDialog } from '../common/ClashPopup';
// HomePage：首页（仪表盘）
// 品牌与当前网络 IP → 主连接与实时速率 → 本月流量摘要 → 代理模式与节点。

import { HomeViewModel, HomeState } from '../viewmodel/HomeViewModel';
import { EdgeToEdgeScroll, ScrollInsets } from '../common/EdgeToEdgeScroll';
import { immersiveRootTitle, ROOT_TITLE_HEIGHT } from '../common/ImmersiveDestinationTitle';
import { BreakpointFunction2D } from '../common/breakpoint/BreakPointSystem2D';
import { ExitChecker, ExitCheckState } from '../service/ExitIp';
import { HomeProxySection } from '../components/HomeProxySection';
import { bundleManager, common } from '@kit.AbilityKit';
import { backgroundKeeper } from '../service/BackgroundKeeper';
import { recoverVpnIfNeeded } from '../service/VpnRecovery';
import { VpnControlService } from '../service/VpnControlService';
import { refreshAllCards } from '../service/CardStateStore';
import { warmUpCore } from '../service/CoreSession';
import { ProfileRepository } from '../service/ProfileRepository';
import { SessionTrafficState, TrafficSessionService } from '../service/TrafficSessionService';
import { I18n } from 'proxy_core';
import { isOwnVpnActive } from '../service/VpnNetworkStatus';
import { sanitizeLogPayload } from '../service/DiagSanitize';

// 首页内容宽度：窄屏满宽，宽屏居中限宽
const PageWidth = BreakpointFunction2D<string>({
  ['xs']: { ['hsm']: '100%', ['hmd']: '100%', ['hlg']: '100%' },
  ['sm']: { ['hsm']: '100%', ['hmd']: '100%', ['hlg']: '100%' },
  ['wide']: { ['hsm']: '100%', ['hmd']: '100%', ['hlg']: '100%' },
  ['md']: { ['hsm']: '100%', ['hmd']: '100%', ['hlg']: '100%' },
  ['lg']: { ['hsm']: '720vp', ['hmd']: '720vp', ['hlg']: '720vp' },
  ['xl']: { ['hsm']: '840vp', ['hmd']: '840vp', ['hlg']: '840vp' },
});

@Component
export struct HomePage {
  @StorageLink('currentWidthBreakpoint') widthBp: number = 1;
  @StorageLink('currentHeightBreakpoint') heightBp: number = 1;
  @StorageLink('ClashH.foregroundEpoch') @Watch('onForegroundEpoch') foregroundEpoch: number = 0;
  @StorageLink('ClashH.appForeground') @Watch('onAppForegroundChanged') appForeground: boolean = true;
  @StorageLink('ClashH.profileChangeEpoch') @Watch('onProfileChanged') profileChangeEpoch: number = 0;
  @StorageLink('ClashH.proxyModeEpoch') @Watch('onProxyModeChanged') proxyModeEpoch: number = 0;
  @StorageLink('ClashH.networkLossEpoch') @Watch('onNetworkLoss') networkLossEpoch: number = 0;
  @Prop @Watch('onActiveChanged') active: boolean = true;
  @State private scrollInsets: ScrollInsets = { top: 0, bottom: 0 };
  private readonly edgeToEdge = new EdgeToEdgeScroll((insets: ScrollInsets): void => { this.scrollInsets = insets; });
  @Prop dockClearance: number = 0;
  private readonly rootTitle: NavigationTitleOptions = immersiveRootTitle();
  /** 跳配置页（无配置 CTA / 订阅行用），由 Index 传入并切换 Tab。 */
  onGoConfig: () => void = () => {};

  private readonly trafficService: TrafficSessionService = TrafficSessionService.getInstance();
  @State private traffic: SessionTrafficState = this.trafficService.currentState();
  private readonly receiveTraffic: (value: SessionTrafficState) => void = (value: SessionTrafficState): void => {
    this.traffic = value;
  };

  @State private routeExit: string = '';
  @State private routeMode: string = 'rule';
  private routeKey: string = '';
  @StorageProp('ClashH.autoCheckExitIp') @Watch('onAutoCheckChanged') autoCheckExitIp: boolean = false;
  private checker: ExitChecker = new ExitChecker();
  @State private ipResult: ExitCheckState = new ExitCheckState();
  private initialIpChecked: boolean = false;
  private foregroundIpRefreshPending: boolean = false;
  private autoIpTimer: number = -1;
  private vm: HomeViewModel = new HomeViewModel();
  /** 普通核对只在后台执行，只有实际重连才占用连接按钮。 */
  private recoveryCheckInFlight: boolean = false;
  /** 模式在首页不可见时切换过：回到可见状态后必须强制对齐真实出口。 */
  private proxyModeRefreshPending: boolean = false;
  @State private reconnecting: boolean = false;
  @State private connectError: string = '';
  @State private appVersionName: string = '';
  // Cold-start recovery must get the profile lease before any preview load.
  @State private previewReady: boolean = false;
  private warmUpStarted: boolean = false;
  private lastRecoveryAttempt: number = 0;
  @State state: HomeState = {
    // 首帧还没有任何证据：先显示「状态核对中」，不能假装「未连接」。
    connected: false, connecting: false, checking: true,
    up: 0, down: 0, upTotal: 0, downTotal: 0,
    currentNode: '', currentProfile: '', version: ''
  };

  aboutToAppear(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName.length > 0) {
        this.appVersionName = 'v' + info.versionName;
      }
    } catch (_) {
      // 查询失败时不展示版本号角标。
    }
    this.checker.onChange = (result: ExitCheckState) => { this.ipResult = result; };
    this.vm.onStateChange = (s: HomeState) => {
      const wasConnected = this.state.connected;
      if (s.connected !== wasConnected) this.checker.reset();
      // 错误属于发起连接时的配置；删除/切换后不能继续显示旧配置的失败。
      if (s.connected || s.currentProfile !== this.state.currentProfile || s.currentProfile.length === 0) this.connectError = '';
      this.state = {
        connected: s.connected, connecting: this.state.connecting,
        // 未知/核对中必须一路透传：不能把 checking 丢掉后显示成「已连接」或「未连接」。
        checking: s.checking ?? false,
        up: s.up, down: s.down, upTotal: s.upTotal, downTotal: s.downTotal,
        currentNode: s.currentNode, currentProfile: s.currentProfile, version: s.version
      };
      if (!this.state.checking) {
        if (!this.initialIpChecked) {
          this.initialIpChecked = true;
          this.foregroundIpRefreshPending = false;
          this.scheduleAutoIpCheck(200);
        } else if (s.connected !== wasConnected) {
          // 开启连接后等待 TUN 与本地代理端口就绪再通过代理查询；关闭连接后等待路由恢复再重新获取。
          this.foregroundIpRefreshPending = false;
          this.scheduleAutoIpCheck(900);
        }
      }
    };
    if (this.active && this.appForeground) {
      this.startVisibleUpdates();
    }
    if (this.appForeground) {
      this.recoverIfNeeded();
    }
  }

  private async runIpCheck(backup: boolean): Promise<void> {
    await this.checker.run(backup, I18n.t('ip_lang') === 'en');
  }

  private clearAutoIpTimer(): void {
    if (this.autoIpTimer !== -1) {
      clearTimeout(this.autoIpTimer);
      this.autoIpTimer = -1;
    }
  }

  private scheduleAutoIpCheck(delayMs: number): void {
    this.clearAutoIpTimer();
    this.autoIpTimer = setTimeout(() => {
      this.autoIpTimer = -1;
      if (!this.appForeground) return;
      if (this.state.checking || this.state.connecting || this.reconnecting) {
        this.foregroundIpRefreshPending = true;
        return;
      }
      void this.runIpCheck(false);
    }, delayMs);
  }

  /** 每次从后台重新打开应用回到首页时，清除旧出口 IP 并重新检测。 */
  private refreshForegroundIpIfNeeded(): void {
    if (!this.foregroundIpRefreshPending || !this.initialIpChecked || !this.active || !this.appForeground) {
      return;
    }
    if (this.state.checking || this.state.connecting || this.reconnecting) {
      return;
    }
    this.foregroundIpRefreshPending = false;
    this.checker.reset();
    this.scheduleAutoIpCheck(200);
  }

  /**
   * 首页一出现就在后台预热内核（拉扩展 + 连 Socket + 应用配置），
   * 用户点「连接」时就只剩建 TUN 一步。失败无副作用，连接流程会自己重来。
   */
  private warmUpCoreInBackground(): void {
    if (this.warmUpStarted) {
      return;
    }
    this.warmUpStarted = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void (async (): Promise<void> => {
      try {
        const store = await new ProfileRepository(context).list();
        if (store.current.length > 0) {
          warmUpCore(context, store.current);
        }
      } catch (error) {
        console.warn('[HomePage] 预热读取配置失败: ' + (error as Error).message);
      }
    })();
  }

  onActiveChanged(): void {
    if (this.active && this.appForeground) {
      this.startVisibleUpdates();
      this.refreshProxyModeDisplay();
      this.refreshForegroundIpIfNeeded();
      this.recoverIfNeeded();
      if (this.previewReady) this.refreshWarmUp();
    } else {
      this.stopVisibleUpdates();
    }
  }

  /**
   * 断开后回到前台时重新预热一次。
   * 一次进程内只预热一次（warmUpCore 内部幂等），断开时会 resetWarmUp，
   * 所以这里可以在每次「重新可见且未连接」时安全地再触发一次。
   */
  private refreshWarmUp(): void {
    if (this.state.connected) {
      return;
    }
    this.warmUpStarted = false;
    this.warmUpCoreInBackground();
  }

  private onAutoCheckChanged(): void {
    if (!this.autoCheckExitIp) this.checker.reset();
  }

  aboutToDisappear(): void {
    this.clearAutoIpTimer();
    this.checker.reset();
    this.stopVisibleUpdates();
  }

  private startVisibleUpdates(): void {
    this.traffic = this.trafficService.currentState();
    this.trafficService.subscribe(this.receiveTraffic);
    this.vm.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
  }

  private stopVisibleUpdates(): void {
    this.trafficService.unsubscribe(this.receiveTraffic);
    this.vm.stop();
  }

  onProfileChanged(): void {
    this.connectError = '';
    if (this.active && this.appForeground) void this.vm.refreshNow();
  }

  /** 模式切换成功后立即刷新真实出口与卡片；页面不可见时留到恢复可见再强制刷新。 */
  onProxyModeChanged(): void {
    this.proxyModeRefreshPending = true;
    this.refreshProxyModeDisplay();
  }

  private refreshProxyModeDisplay(): void {
    if (!this.proxyModeRefreshPending || !this.active || !this.appForeground) {
      return;
    }
    this.proxyModeRefreshPending = false;
    // refreshNow 绕过节流，不沿用切换前缓存的出口名。
    void this.vm.refreshNow();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void refreshAllCards(context, false);
  }

  onForegroundEpoch(): void {
    if (this.appForeground) {
      this.recoverIfNeeded();
    }
  }

  onAppForegroundChanged(): void {
    if (this.appForeground) {
      this.foregroundIpRefreshPending = true;
      if (this.active) {
        this.startVisibleUpdates();
        this.refreshProxyModeDisplay();
        this.refreshForegroundIpIfNeeded();
      }
      this.recoverIfNeeded();
    } else {
      this.clearAutoIpTimer();
      this.stopVisibleUpdates();
    }
  }

  onNetworkLoss(): void {
    this.recoverIfNeeded();
  }

  /** 回到 App 后先核对系统 VPN，再依据上次用户意图自动恢复。 */
  private async recoverIfNeeded(): Promise<void> {
    if (this.recoveryCheckInFlight || this.state.connecting) {
      return;
    }
    this.recoveryCheckInFlight = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await this.vm.refreshNow();
      // 首页会保留一次采样丢失前的连接态。唤醒时用系统网卡复核，再决定能否跳过恢复。
      if (this.state.connected && await isOwnVpnActive() === true) {
        await backgroundKeeper.start(context);
        return;
      }
      if (Date.now() - this.lastRecoveryAttempt < (this.appForeground ? 5000 : 30000)) {
        return;
      }
      this.lastRecoveryAttempt = Date.now();
      // 与 netLost / continuousTaskCancel / 冷启动共用同一入口：
      // 先推「恢复中…」，恢复失败才让卡片落到「已断开 · 点此恢复」。
      await recoverVpnIfNeeded(context, (running: boolean): void => {
        this.reconnecting = running;
      });
      await this.vm.refreshNow();
    } catch (error) {
      console.error('[HomePage] 自动恢复检查失败: ' + (error as Error).message);
    } finally {
      this.recoveryCheckInFlight = false;
      if (!this.previewReady && this.appForeground) {
        this.previewReady = true;
        if (!this.state.connected && !this.state.connecting && this.active) this.warmUpCoreInBackground();
      }
      if (this.foregroundIpRefreshPending) {
        this.refreshForegroundIpIfNeeded();
      }
    }
  }

  async onToggleConnect(): Promise<void> {
    if (this.reconnecting || this.state.connecting || VpnControlService.isConnecting()) {
      return;
    }
    // 已连接优先走断开，不让任何新手引导吞掉用户的停止操作。
    if (this.state.connected) {
      await this.stopVpn();
      return;
    }
    if (this.needsConfig()) {
      this.onGoConfig();
      return;
    }
    await this.startVpn();
  }

  // 连接/断开的完整流程收敛到 VpnControlService，桌面卡片 call 事件复用同一套语义。
  private async startVpn(automatic: boolean = false): Promise<void> {
    if (!automatic) this.connectError = '';
    this.updateConnecting(true);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      await VpnControlService.start(context, automatic);
      this.connectError = '';
      await this.vm.refreshNow();
    } catch (e) {
      // 配置仍在操作时连接尚未启动。只给临时提示，避免留下错误的授权引导。
      const reason = (e as Error)?.message || I18n.t('common_try_again');
      if (reason === I18n.t('subscription_operation_busy') || reason === I18n.t('vpn_busy')) {
        if (!automatic) this.toast(reason);
        return;
      }
      if (!automatic) {
        const safe = sanitizeLogPayload(reason);
        const detail: string = safe.split('\n')[0].trim().substring(0, 100);
        this.connectError = I18n.t('home_connect_failed', detail);
        this.toast(this.connectError);
      } else {
        console.error('[HomePage] 自动恢复失败: ' + reason);
      }
      // 只在系统明确确认网卡消失时发布断开；同时作废开始于清理前的旧轮询，防止闪回已连接。
      if ((await isOwnVpnActive()) === false) this.vm.confirmStopped();
      else await this.vm.refreshNow();
    } finally {
      this.updateConnecting(false);
      void refreshAllCards(context, false);
    }
  }

  private async stopVpn(): Promise<void> {
    this.connectError = '';
    this.updateConnecting(true);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const result = await VpnControlService.stop(context);
      if (result.confirmed) {
        this.vm.confirmStopped();
      } else {
        // The system has not yet confirmed teardown; don't flash a false state.
        await this.vm.refreshNow();
      }
      result.warnings.forEach((warning: string) => this.toast(warning));
    } catch (e) {
      this.toast((e as Error).message);
    } finally {
      this.updateConnecting(false);
      void refreshAllCards(context, false);
    }
  }

  private updateConnecting(connecting: boolean): void {
    this.state = {
      connected: this.state.connected,
      connecting, checking: this.state.checking,
      up: this.state.up,
      down: this.state.down,
      upTotal: this.state.upTotal,
      downTotal: this.state.downTotal,
      currentNode: this.state.currentNode,
      currentProfile: this.state.currentProfile,
      version: this.state.version
    };
  }

  private needsConfig(): boolean {
    return !this.state.checking && !this.state.connected && this.state.currentProfile.length === 0;
  }

  /** 状态行优先级：连接中 > 证据未知 > 已连接 > 未连接。 */
  private connectionStatus(): ResourceStr {
    if (this.state.connecting || this.reconnecting) {
      return $r('app.string.home_connecting');
    }
    if (this.state.checking) {
      return $r('app.string.home_checking');
    }
    return this.state.connected ? $r('app.string.home_connected') : $r('app.string.home_disconnected');
  }

  private toast(message: string): void {
    try {
      showClashToast(this.getUIContext(), message);
    } catch (error) {
      console.warn('[HomePage] 显示提示失败: ' + (error as Error).message);
    }
  }

  formatSpeed(b: number): string {
    if (b < 1024) return b.toFixed(0) + ' B/s';
    if (b < 1024 * 1024) return (b / 1024).toFixed(1) + ' KB/s';
    if (b < 1024 * 1024 * 1024) return (b / 1024 / 1024).toFixed(1) + ' MB/s';
    return (b / 1024 / 1024 / 1024).toFixed(2) + ' GB/s';
  }

  formatBytes(b: number): string {
    if (b < 1024) return b.toFixed(0) + ' B';
    if (b < 1024 * 1024) return (b / 1024).toFixed(1) + ' KB';
    if (b < 1024 * 1024 * 1024) return (b / 1024 / 1024).toFixed(1) + ' MB';
    return (b / 1024 / 1024 / 1024).toFixed(2) + ' GB';
  }

  private showIpDetails(): void {
    const info = this.ipResult.info;
    if (!info) return;
    const mode = this.routeMode === 'global' ? 'proxy_mode_global' :
      this.routeMode === 'direct' ? 'proxy_mode_direct' : 'proxy_mode_rule';
    const lines = [
      I18n.t('ip_location', info.location || I18n.t('ip_unknown_place')),
      'IPv4  ' + info.ip,
      I18n.t('ip_operator', info.isp || '—'),
      'ASN  ' + (info.asn || '—'),
      I18n.t('ip_mode', I18n.t(mode)),
      I18n.t('ip_time', this.ipResult.checked),
      I18n.t('ip_source', this.ipResult.backup ? 'checkip.amazonaws.com' : 'ipwho.is'),
      '', I18n.t('ip_scope')
    ];
    showClashDialog(this.getUIContext(), {
      title: $r('app.string.ip_details'),
      message: lines.join('\n'),
      buttons: [
        { text: $r('app.string.ip_again'), color: $r('app.color.brand_text') },
        { text: $r('app.string.common_close'), color: '#666666' }
      ]
    }).then((res) => {
      if (res.index === 0) {
        void this.runIpCheck(this.ipResult.backup);
      }
    }).catch(() => {});
  }

  private onHeaderIpClick(): void {
    if (this.ipResult.busy) return;
    if (this.ipResult.info) {
      this.showIpDetails();
      return;
    }
    const useBackup = this.ipResult.failed ? !this.ipResult.backup : false;
    void this.runIpCheck(useBackup);
  }

  @Builder
  private BrandTitle() {
    Row({ space: 10 }) {
      Image($r('app.media.clashh_logo')).width(36).height(36).objectFit(ImageFit.Contain)
      Row({ space: 4 }) {
        Text('ClashH')
          .fontSize(21)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        if (this.appVersionName.length > 0) {
          Text(this.appVersionName)
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand_text'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(6)
            .backgroundColor('#14477EFF')
        }
      }
      .alignItems(VerticalAlign.Top)
      .layoutWeight(1)
      Row({ space: 5 }) {
        if (this.ipResult.busy) {
          LoadingProgress().width(14).height(14).color($r('app.color.brand_text'))
          Text($r('app.string.ip_wait'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand_text'))
            .maxLines(1)
        } else if (this.ipResult.info) {
          Text(this.ipResult.info.flag).fontSize(13).accessibilityLevel('no')
          Text(this.ipResult.info.ip)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 140 })
        } else if (this.ipResult.failed) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(13)
            .fontColor([$r('app.color.error')])
          Text($r('app.string.ip_again'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.error'))
            .maxLines(1)
        } else {
          SymbolGlyph($r('sys.symbol.globe_and_keyboard'))
            .fontSize(13)
            .fontColor([$r('app.color.brand_text')])
          Text($r('app.string.ip_check'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand_text'))
            .maxLines(1)
        }
      }
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(14)
      .backgroundColor(this.ipResult.failed ? '#14E84026' : $r('app.color.button_container_background'))
      .alignItems(VerticalAlign.Center)
      .accessibilityText($r('app.string.ip_check'))
      .onClick(() => this.onHeaderIpClick())
    }
    .width(PageWidth(this.widthBp, this.heightBp)).constraintSize({ maxWidth: 840 })
    .padding({ left: 16, right: 16 })
    .height(ROOT_TITLE_HEIGHT)
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Navigation() {
      this.HomeRoot()
    }
    .mode(NavigationMode.Stack)
    .title({ builder: this.BrandTitle, height: ROOT_TITLE_HEIGHT }, this.rootTitle)
    .titleMode(NavigationTitleMode.Mini)
    .hideBackButton(true)
    .hideToolBar(true)
    .width('100%').height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  private HomeRoot() {
    Stack({ alignContent: Alignment.Top }) {
      HomeProxySection({
        active: this.active && this.appForeground && this.previewReady,
        currentProfile: this.state.currentProfile,
        onGoConfig: () => this.onGoConfig(),
        onSelected: () => {
          if (this.state.connected && !this.state.connecting && !this.reconnecting) {
            this.scheduleAutoIpCheck(450);
          }
        },
        onRoute: (exit: string, mode: string, key: string) => {
          const hadRoute = this.routeKey.length > 0;
          const effectiveChanged = hadRoute && (this.routeMode !== mode || this.routeExit !== exit);
          backgroundKeeper.setExit(exit);
          this.routeExit = exit;
          this.routeMode = mode;
          this.routeKey = key;
          if (effectiveChanged && this.state.connected && !this.state.connecting && !this.reconnecting) {
            // 仅在已连接且代理模式或主出口真正变化时防抖重测，避免无关分组刷新或首帧加载清空 IP 结果。
            this.scheduleAutoIpCheck(450);
          }
        },
        overview: () => { this.HomeOverview(); },
        contentWidth: PageWidth(this.widthBp, this.heightBp),
        topInset: ROOT_TITLE_HEIGHT + this.scrollInsets.top + 6,
        bottomInset: this.dockClearance + this.scrollInsets.bottom,
        onViewportChange: (area: Area) => { this.edgeToEdge.measureScroll(area); }
      })
    }
    .width('100%').height('100%').backgroundColor($r('sys.color.background_secondary'))
    .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureSafe(area); })
  }

  private statusDotColor(): ResourceColor {
    if (this.state.connecting || this.reconnecting || this.state.checking) {
      return $r('app.color.warning');
    }
    return this.state.connected ? $r('app.color.success') : $r('sys.color.font_tertiary');
  }

  private heroBadgeBg(): ResourceColor {
    if (this.state.connecting || this.reconnecting || this.state.checking) {
      return '#1FFFBF52';
    }
    return this.state.connected ? '#1A1B8A5A' : '#14477EFF';
  }

  private heroIconColor(): Resource {
    if (this.state.connecting || this.reconnecting || this.state.checking) {
      return $r('app.color.warning');
    }
    return this.state.connected ? $r('app.color.success') : $r('app.color.brand');
  }

  @Builder
  private HomeOverview() {
    Column({ space: 10 }) {
      // 主连接与实时速率卡片：首屏核心控制与实时状态收拢在一处，释放首屏空间给模式与节点。
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.network_acceleration'))
              .fontSize(20)
              .fontColor([this.heroIconColor()])
          }
          .width(42)
          .height(42)
          .borderRadius(21)
          .backgroundColor(this.heroBadgeBg())

          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Row()
                .width(7)
                .height(7)
                .borderRadius(3.5)
                .backgroundColor(this.statusDotColor())
              Text(this.connectionStatus())
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.state.connected ? $r('app.color.success') : $r('sys.color.font_secondary'))
            }
            .alignItems(VerticalAlign.Center)

            Text(this.state.currentProfile || $r('app.string.home_no_profile'))
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .justifyContent(FlexAlign.Center)

          Button((this.state.connecting || this.reconnecting) ? $r('app.string.home_connecting') :
            (this.needsConfig() ? $r('app.string.home_go_config') :
              (this.state.connected ? $r('app.string.home_disconnect') : $r('app.string.home_connect'))))
            .type(ButtonType.Capsule)
            .height(38)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(this.state.connected ? $r('app.color.error') : $r('app.color.brand'))
            .fontColor(Color.White)
            .padding({ left: 20, right: 20 })
            .enabled(!this.state.connecting && !this.reconnecting)
            .onClick(() => this.onToggleConnect())
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (!this.state.connected && !this.state.connecting && this.connectError.length > 0) {
          Column({ space: 3 }) {
            Text(this.connectError)
              .fontSize(12)
              .fontColor($r('app.color.error'))
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text($r('app.string.experience_connect_next'))
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(10)
          .borderRadius(10)
          .backgroundColor('#12E84026')
        }

        Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5)

        // 实时上下行与本次连接总量（三栏紧凑排布）
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text($r('app.string.home_upload'))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
            Text(this.formatSpeed(this.state.connected ? this.traffic.up : 0))
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.speed_up_icon'))
              .maxLines(1)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Column({ space: 2 }) {
            Text($r('app.string.home_download'))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
            Text(this.formatSpeed(this.state.connected ? this.traffic.down : 0))
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.speed_down_icon'))
              .maxLines(1)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Column({ space: 2 }) {
            Text($r('app.string.home_session_total'))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
            Text(this.formatBytes(this.state.connected && this.traffic.connected ?
              this.traffic.sessionUp + this.traffic.sessionDown : 0))
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')
      }
      .padding(16)
      .width('100%')
      .borderRadius(20)
      .backgroundColor($r('sys.color.comp_background_primary'))
      .border({
        width: this.state.connected ? 1 : 0,
        color: this.state.connected ? '#331B8A5A' : Color.Transparent
      })

      if (this.needsConfig() && !this.state.connecting && !this.reconnecting) {
        Column({ space: 6 }) {
          Text($r('app.string.experience_start_title'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text($r('app.string.experience_start_steps'))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .backgroundColor($r('sys.color.comp_background_primary'))
        .borderRadius(16)
      }

    }.width('100%')
  }
}
