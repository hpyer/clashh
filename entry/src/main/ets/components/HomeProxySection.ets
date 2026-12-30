import { showClashToast } from '../common/ClashPopup';
// HomeProxySection：首页代理区
// 复用 ProxyViewModel（与原代理页同一套逻辑，不另起状态）：
// 模式切换（规则、全局、直连等宽）、当前订阅、代理组/选中节点、延迟动作。
// 页面打开只刷新列表，不自动全量测速；延迟分 loading/新鲜/陈旧/不可用/超时四态展示。
// 不使用 blur/不透明垫底冒充玻璃，仅用 container_background 卡片；无自建 timer 轮询。

import { ProxyViewModel } from '../viewmodel/ProxyViewModel';
import { HomeProxyListDataSource, HomeProxyListRow } from '../viewmodel/HomeProxyListDataSource';
import { mainProxyPlan, GroupRoute } from '../viewmodel/MainProxyPlan';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { I18n, ProxyGroup } from 'proxy_core';
import { groupDisplayName } from '../service/ShareLinkModel';

// 延迟着色阈值（ms），与原代理页保持一致。
const DELAY_GOOD_MS = 280;
const DELAY_FAIR_MS = 660;
/** 启动/切换配置后稍等内核 DNS 与初始分组就绪再发起自动探测，减少冷启动超时。 */
const AUTO_PROBE_DELAY_MS = 1200;

@Component
export struct HomeProxySection {
  @Prop @Watch('onActiveChanged') active: boolean = false;
  /** 当前订阅名（由首页 HomeViewModel 提供，本组件不再另读仓库）。 */
  @Prop currentProfile: string = '';
  /** 无配置 CTA / 订阅行点击：跳配置页，由 Index 传入并切换 Tab。 */
  onGoConfig: () => void = () => {};

  @BuilderParam overview: () => void = this.EmptyOverview;
  @Prop contentWidth: Length = '100%';
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onViewportChange: (area: Area) => void = () => {};
  private readonly rows: HomeProxyListDataSource = new HomeProxyListDataSource();
  onSelected: () => void = () => {};
  onRoute: (exit: string, mode: string, key: string) => void = () => {};
  private pinKey: string = '';
  private pin: string = '';
  private pinStore?: preferences.Preferences;
  private vm: ProxyViewModel = new ProxyViewModel();
  /** 内层按钮点击时刻（ClickEvent 无 stopPropagation，用时间窗抑制行冒泡）。 */
  private lastInnerClick: number = 0;

  private markInnerClick(): void {
    this.lastInnerClick = Date.now();
  }

  private rowToggle(name: string): void {
    if (Date.now() - this.lastInnerClick < 350) {
      return;
    }
    this.vm.toggleGroup(name);
  }

  private nodeSelect(group: string, name: string): void {
    if (Date.now() - this.lastInnerClick < 350) {
      return;
    }
    this.selectProxy(group, name);
  }
  private modes: string[] = ['rule', 'global', 'direct'];

  @State loading: boolean = false;
  @State waitingForCore: boolean = false;
  @State error: string = '';
  @State hasProfile: boolean = false;
  @State groupCount: number = 0;
  @State hiddenGroupCount: number = 0;
  @State showHiddenGroups: boolean = false;
  @State testingAll: boolean = false;
  @State mode: string = 'rule';
  @State private switching: boolean = false;
  @State private preparingGlobal: boolean = false;
  private pickingGlobal: boolean = false;
  private visibleGroups: ProxyGroup[] = [];
  /** 记录各节点最近一次自动探测时间，用于陈旧(stale)后自动刷新且避免短时间内重复触发。 */
  private lastAutoProbeAt: Map<string, number> = new Map();
  private lastAutoProbeProfile: string = '';
  private autoProbeTimer: number = -1;
  private latestRoutes: Map<string, GroupRoute> = new Map();

  aboutToAppear(): void {
    this.vm.onChange = () => {
      this.syncViewState();
    };
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void this.vm.hydrateFromCache(context);
    if (this.active) {
      this.refresh();
    }
  }

  onActiveChanged(): void {
    if (this.active) {
      this.refresh();
    } else {
      // 离开首页时取消尚未发出的测速任务，并作废尚在等待租约的预览刷新。
      this.cancelAutoProbeTimer();
      this.vm.cancelRefresh();
      this.vm.cancelDelayTests();
    }
  }

  aboutToDisappear(): void {
    this.cancelAutoProbeTimer();
    this.vm.cancelRefresh();
    this.vm.cancelDelayTests();
  }

  private cancelAutoProbeTimer(): void {
    if (this.autoProbeTimer !== -1) {
      clearTimeout(this.autoProbeTimer);
      this.autoProbeTimer = -1;
    }
  }

  private refresh(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    // 已有代理列表时静默刷新：切回本页不闪 loading，后台更新数据。
    this.vm.refresh(context, this.vm.groups.length > 0);
  }

  private retry(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.vm.refresh(context, false);
  }

  private async togglePin(name: string): Promise<void> {
    const store = this.pinStore;
    const key = this.pinKey;
    if (!store || !key) {
      this.toast(this.getStr('app.string.proxy_pin_error'));
      return;
    }
    try {
      const next = name === this.pin ? '' : name;
      if (next) store.putSync(key, next);
      else store.deleteSync(key);
      this.pin = next;
      this.syncViewState();
      await store.flush();
    } catch (_) {
      this.toast(this.getStr('app.string.proxy_pin_error'));
    }
  }

  private syncViewState(): void {
    this.loading = this.vm.loading;
    this.error = this.vm.error;
    this.waitingForCore = this.vm.waitingForCore;
    this.hasProfile = this.vm.hasProfile;
    if (this.pinKey !== this.vm.profileKey) {
      this.pickingGlobal = false;
      this.pinKey = this.vm.profileKey;
      this.pin = '';
      try {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        this.pinStore = preferences.getPreferencesSync(ctx, { name: 'home_proxy_pins' });
        if (this.pinKey) this.pin = this.pinStore.getSync(this.pinKey, '') as string;
      } catch (_) {
        this.pinStore = undefined;
      }
    }
    const hiddenCount = this.vm.groups.filter((g) => g.hidden === true && g.name !== 'GLOBAL').length;
    this.hiddenGroupCount = hiddenCount;
    this.testingAll = this.vm.testingAll;
    if (this.vm.mode !== 'direct') this.pickingGlobal = false;
    const candidateGroups = this.showHiddenGroups
      ? this.vm.groups
      : this.vm.groups.filter((g) => g.hidden !== true || g.name === 'GLOBAL');
    const plan = mainProxyPlan(candidateGroups, this.vm.proxies, this.vm.mode, '', this.vm.matchTarget,
      this.pickingGlobal);
    this.preparingGlobal = this.vm.mode !== 'global' && plan.groups[0]?.name === 'GLOBAL';
    // 规则模式严格按配置文件顺序展示代理组，无规则分组时回退展示 GLOBAL 以便预选全局出口。
    const ruleGroups = candidateGroups.filter((g) => g.name !== 'GLOBAL');
    const displayGroups = this.vm.mode === 'rule'
      ? (ruleGroups.length > 0 ? ruleGroups : plan.groups)
      : plan.groups;
    this.visibleGroups = displayGroups;
    this.groupCount = displayGroups.length;
    const root = plan.routes.get(plan.main);
    const exit = this.vm.mode === 'direct' ? 'DIRECT' : (root?.exit ?? '');
    const choices = this.vm.groups.map((g) => JSON.stringify([g.name, g.now ?? ''])).sort();
    this.onRoute(exit, this.vm.mode, JSON.stringify([this.pinKey, this.vm.mode, ...choices]));
    this.mode = this.vm.mode;
    const now = Date.now();
    this.rows.update(displayGroups, this.vm.proxies, this.vm.expanded, this.vm.testingGroups,
      (name: string, groupName?: string) => this.vm.delayDisplay(name, now, groupName ?? ''), plan.routes, true);
    this.latestRoutes = plan.routes;
    this.scheduleAutoProbe(displayGroups);
  }

  /** 启动或切换配置后延迟触发自动探测，避开内核刚 Load 时的 DNS/TLS 冷启动高峰。 */
  private scheduleAutoProbe(groups: ProxyGroup[]): void {
    if (!this.active || !this.vm.liveLoaded || this.vm.mode === 'direct' || groups.length === 0 ||
      this.vm.testingGroup.length > 0 || this.vm.testingAll) {
      this.cancelAutoProbeTimer();
      return;
    }
    if (this.lastAutoProbeProfile !== this.vm.profileKey) {
      this.lastAutoProbeProfile = this.vm.profileKey;
      this.lastAutoProbeAt.clear();
      this.cancelAutoProbeTimer();
    }
    if (this.autoProbeTimer !== -1) {
      return;
    }
    this.autoProbeTimer = setTimeout(() => {
      this.autoProbeTimer = -1;
      this.autoProbeVisibleExits(this.visibleGroups, this.latestRoutes, Date.now());
    }, AUTO_PROBE_DELAY_MS);
  }

  /** 进入首页、切回前台或延迟过期(stale)时，自动刷新可见代理组当前出口的延迟。 */
  private autoProbeVisibleExits(groups: ProxyGroup[], routes: Map<string, GroupRoute>, now: number): void {
    if (!this.active || !this.vm.liveLoaded || this.vm.mode === 'direct' || groups.length === 0 ||
      this.vm.testingGroup.length > 0 || this.vm.testingAll) {
      return;
    }
    const targets: string[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const route = routes.get(g.name);
      const target = (route?.exit && route.exit.length > 0) ? route.exit : (g.now ?? '');
      if (target.length === 0 || target === '--' || target === 'DIRECT' || target === 'REJECT' ||
        target === 'REJECT-DROP' || target === 'PASS') {
        continue;
      }
      const display = this.vm.delayDisplay(target, now, g.name);
      if (display.state === 'unknown' || display.state === 'stale') {
        const lastAt = this.lastAutoProbeAt.get(target) ?? 0;
        if (now - lastAt >= 60 * 1000) {
          this.lastAutoProbeAt.set(target, now);
          targets.push(target);
        }
      }
    }
    if (targets.length > 0) {
      void this.vm.testNodes(targets);
    }
  }

  private testGroup(name: string): void {
    if (!this.vm.liveLoaded) {
      this.toast(this.getStr('app.string.home_proxy_loading'));
      return;
    }
    this.cancelAutoProbeTimer();
    const group = this.vm.groups.find((item) => item.name === name);
    if (group !== undefined) void this.vm.testGroup(group);
  }

  private testAllGroups(): void {
    if (!this.vm.liveLoaded) {
      this.toast(this.getStr('app.string.home_proxy_loading'));
      return;
    }
    this.cancelAutoProbeTimer();
    if (this.visibleGroups.length > 0) {
      void this.vm.testAllGroups(this.visibleGroups);
    }
  }

  private toggleShowHidden(): void {
    this.showHiddenGroups = !this.showHiddenGroups;
    this.syncViewState();
  }

  private async selectProxy(groupName: string, proxyName: string): Promise<void> {
    if (this.switching) return;
    if (!this.vm.liveLoaded) {
      this.toast(this.getStr('app.string.home_proxy_loading'));
      return;
    }
    const preparing = this.preparingGlobal && groupName === 'GLOBAL';
    if (preparing) this.switching = true;
    try {
      const profile = this.vm.profileKey;
      const before = this.vm.groups.find((g) => g.name === groupName)?.now;
      await this.vm.selectProxy(groupName, proxyName);
      const after = this.vm.groups.find((g) => g.name === groupName)?.now;
      if (profile !== this.vm.profileKey) return;
      if (!preparing && this.active && before !== after && after === proxyName) {
        this.onSelected();
      }
      this.toast(I18n.t(preparing ? 'global_choice_saved' : 'proxy_selected', proxyName));
    } catch (error) {
      this.toast(I18n.t('proxy_switch_failed', (error as Error).message));
    } finally {
      if (preparing) this.switching = false;
    }
  }

  /** 失败必须提示并保留原模式；成功由内核确认后再通知首页刷新真实出口。 */
  private async setMode(mode: string): Promise<void> {
    if (this.switching || mode === this.mode) return;
    if (!this.vm.liveLoaded) {
      this.toast(this.getStr('app.string.home_proxy_loading'));
      return;
    }
    if (mode === 'global' && this.vm.needsGlobalChoice()) {
      this.pickingGlobal = true;
      if (!this.vm.expanded.has('GLOBAL')) this.vm.toggleGroup('GLOBAL');
      else this.syncViewState();
      this.toast(I18n.t('global_choice_hint'));
      return;
    }
    this.switching = true;
    try {
      await this.vm.setMode(mode);
    } catch (error) {
      this.toast(I18n.t('proxy_switch_failed', (error as Error).message));
    } finally {
      this.switching = false;
    }
  }

  private toast(message: string): void {
    try {
      showClashToast(this.getUIContext(), message);
    } catch (error) {
      console.warn('[HomeProxySection] 显示提示失败: ' + (error as Error).message);
    }
  }

  private delayText(row: HomeProxyListRow): string {
    if (row.delayState === 'unknown') return '--';
    if (row.delayState === 'timeout') return this.getStr('app.string.home_delay_timeout');
    if (row.delayState === 'error') return this.getStr('app.string.home_delay_failed');
    return row.delay + 'ms' + (row.delayState === 'stale' ? this.getStr('app.string.home_delay_stale') : '');
  }

  /** 节点协议简写标签（替代杂乱 emoji，保持统一克制的视觉语言）。 */
  nodeProtocolTag(type: string): string {
    const map: Record<string, string> = {
      'Shadowsocks': 'SS',
      'ShadowsocksR': 'SSR',
      'Vmess': 'VMess',
      'Vless': 'VLESS',
      'Trojan': 'Trojan',
      'Hysteria': 'HY',
      'Hysteria2': 'HY2',
      'Tuic': 'TUIC',
      'WireGuard': 'WG',
      'AnyTLS': 'AnyTLS',
      'Direct': 'DIRECT',
      'Reject': 'REJECT',
      'Selector': 'GROUP',
      'URLTest': 'AUTO',
      'Fallback': 'FALLBACK'
    };
    return map[type] ?? (type.length > 0 ? type.substring(0, 6).toUpperCase() : 'NODE');
  }

  /** 模式文案（复用代理页文案资源）。 */
  modeLabel(mode: string): string {
    if (mode === 'rule') {
      return this.getStr('app.string.proxy_mode_rule');
    }
    if (mode === 'global') {
      return this.getStr('app.string.proxy_mode_global');
    }
    return this.getStr('app.string.proxy_mode_direct');
  }

  /**
   * 模式注解：规则模式下各组独立选择（组头显示的是该组的选中，而非全局出口）；
   * 全局模式下突出出口节点；直连模式下流量不经过代理。
   */
  modeHint(): Resource {
    if (this.preparingGlobal) {
      return $r('app.string.global_choice_hint');
    }
    if (this.mode === 'global') {
      return $r('app.string.home_mode_hint_global');
    }
    if (this.mode === 'direct') {
      return $r('app.string.home_mode_hint_direct');
    }
    return $r('app.string.home_mode_hint_rule');
  }

  getStr(key: string): string {
    try {
      return (this.getUIContext().getHostContext() as common.UIAbilityContext)
        .resourceManager.getStringByNameSync(key.split('.').pop() as string);
    } catch (error) {
      console.warn('[HomeProxySection] 读取文案失败: ' + (error as Error).message);
      return key;
    }
  }

  @Builder
  private EmptyOverview() { Column() {} }

  build() {
    List() {
      LazyForEach(this.rows, (row: HomeProxyListRow) => {
        ListItem() {
          if (row.kind === 'overview') {
            this.overview()
          } else if (row.kind === 'mode') {
            this.ModeRow()
          } else if (row.kind === 'intro') {
            if (this.mode !== 'direct') {
              this.ProxyIntro()
            }
          } else if (row.kind === 'group') {
            this.GroupHeader(row)
          } else {
            this.NodeRow(row)
          }
        }
        .width('100%')
        .padding({ top: row.kind === 'overview' ? this.topInset : 0,
          bottom: row.kind === 'overview' ? 12 : (row.kind === 'mode' ? 10 : 0) })
        .backgroundColor(row.kind === 'overview' || row.kind === 'mode' || (row.kind === 'intro' && this.mode === 'direct')
          ? Color.Transparent : $r('sys.color.comp_background_primary'))
        .borderRadius({ topLeft: row.kind === 'intro' ? 16 : 0, topRight: row.kind === 'intro' ? 16 : 0,
          bottomLeft: row.last || (row.kind === 'intro' && this.groupCount === 0) ? 16 : 0,
          bottomRight: row.last || (row.kind === 'intro' && this.groupCount === 0) ? 16 : 0 })
        .clip(true)
      }, (row: HomeProxyListRow) => row.id + ':' + row.revision)
    }
    .width(this.contentWidth).constraintSize({ maxWidth: 840 }).height(LayoutPolicy.matchParent)
    .padding({ left: 16, right: 16 })
    .contentEndOffset(this.bottomInset)
    .cachedCount(3)
    .scrollBar(BarState.Off)
    .clipContent(ContentClipMode.BOUNDARY)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onAreaChange((_: Area, area: Area) => this.onViewportChange(area))
  }

  @Builder
  private ProxyIntro() {
    Column({ space: 0 }) {
      Row({ space: 8 }) {
        Text($r('app.string.home_proxy_title'))
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        if (this.hiddenGroupCount > 0 && this.mode !== 'direct') {
          Row({ space: 4 }) {
            Text($r('app.string.proxy_show_hidden'))
              .fontSize(11)
              .fontWeight(this.showHiddenGroups ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.showHiddenGroups ? $r('app.color.brand_text') : $r('sys.color.font_secondary'))
          }
          .height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .backgroundColor(this.showHiddenGroups ? '#18477EFF' : $r('app.color.button_container_background'))
          .alignItems(VerticalAlign.Center)
          .onClick(() => this.toggleShowHidden())
        }
        if (this.groupCount > 0 && this.mode !== 'direct') {
          if (this.testingAll) {
            Row({ space: 5 }) {
              LoadingProgress().width(13).height(13).color($r('app.color.brand_text'))
              Text($r('app.string.proxy_latency_testing'))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.brand_text'))
            }
            .height(28)
            .padding({ left: 10, right: 10 })
            .borderRadius(14)
            .backgroundColor('#18477EFF')
            .alignItems(VerticalAlign.Center)
          } else {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.network_acceleration'))
                .fontSize(13)
                .fontColor([$r('app.color.brand_text')])
              Text($r('app.string.proxy_test_all'))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.brand_text'))
            }
            .height(28)
            .padding({ left: 10, right: 10 })
            .borderRadius(14)
            .backgroundColor('#14477EFF')
            .alignItems(VerticalAlign.Center)
            .accessibilityText($r('app.string.proxy_test_all'))
            .onClick(() => this.testAllGroups())
          }
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .alignItems(VerticalAlign.Center)

      Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5)
      if (this.switching || (this.groupCount === 0 && (this.loading || !this.active))) {
        Row({ space: 10 }) {
          LoadingProgress().width(20).height(20)
          Text($r('app.string.home_proxy_loading'))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .padding(16)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.groupCount === 0 && (this.waitingForCore || this.error.length > 0)) {
        Column({ space: 10 }) {
          Text(this.waitingForCore ? $r('app.string.home_proxy_waiting') : $r('app.string.home_proxy_load_failed'))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .textAlign(TextAlign.Center)
          Button($r('app.string.home_proxy_retry'))
            .height(32)
            .fontSize(12)
            .type(ButtonType.Capsule)
            .onClick(() => this.retry())
        }
        .padding(16)
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      } else if (!this.hasProfile) {
        Column({ space: 10 }) {
          Text($r('app.string.home_no_profile'))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Button($r('app.string.home_go_config'))
            .height(34)
            .fontSize(13)
            .type(ButtonType.Capsule)
            .onClick(() => this.onGoConfig())
        }
        .padding(16)
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      } else if (this.groupCount === 0 && this.mode !== 'direct') {
        Column({ space: 10 }) {
          Text($r('app.string.home_proxy_empty'))
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .padding(16)
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
    }
  }

  @Builder
  private ModeRow() {
    Row({ space: 4 }) {
      ForEach(this.modes, (mode: string) => {
        Button(this.modeLabel(mode), { type: ButtonType.Normal })
          .layoutWeight(1)
          .height(38)
          .borderRadius(11)
          .fontSize(14)
          .fontWeight(this.mode === mode ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.mode === mode ? Color.White : $r('sys.color.font_secondary'))
          .backgroundColor(this.mode === mode ? $r('app.color.brand') : Color.Transparent)
          .accessibilityChecked(this.mode === mode)
          .enabled(!this.switching && this.hasProfile && this.active)
          .onClick(() => { this.setMode(mode); })
      }, (m: string) => m)
    }
    .width('100%')
    .padding(4)
    .borderRadius(15)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private GroupHeader(row: HomeProxyListRow) {
    Column() {
      if (!row.first) {
        Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5)
      }
      // 组头（点击展开/收起）
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(groupDisplayName(row.group))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 4 }) {
            if (row.current !== '--' && row.route?.exit && row.route.exit.length > 0 &&
              row.current !== row.route.exit && row.current !== 'undefined') {
              Text(row.current + ' →').fontSize(11).fontColor($r('sys.color.font_tertiary'))
                .constraintSize({ maxWidth: '42%' }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            Text(row.route?.dynamic ? $r('app.string.proxy_dynamic') : (row.route?.exit || row.current || '—'))
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        // 该组当前出口延迟；点击直接对该组测速，测速中显示转圈。
        if (row.testing || row.delayState === 'testing') {
          Stack({ alignContent: Alignment.Center }) {
            LoadingProgress().width(14).height(14).color($r('app.color.brand_text'))
          }
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(12)
          .backgroundColor('#14477EFF')
          .accessibilityText($r('app.string.proxy_latency_testing'))
          .onClick(() => { this.markInnerClick(); })
        } else {
          Text(this.delayText(row))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.delayColor(row))
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor($r('app.color.button_container_background'))
            .accessibilityText($r('app.string.proxy_latency_test'))
            .onClick(() => {
              this.markInnerClick();
              this.testGroup(row.group);
            })
        }
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
          .rotate({ angle: row.expanded ? 90 : 0 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.rowToggle(row.group))

    }.width('100%')
  }

  /** 节点行：点行切换节点；点延迟只测该单个节点（不触发切换）。 */
  @Builder
  NodeRow(row: HomeProxyListRow) {
    Row({ space: 8 }) {
      Column()
        .width(3)
        .height(20)
        .borderRadius(2)
        .backgroundColor(row.selected ? $r('app.color.brand') : Color.Transparent)
      Text(this.nodeProtocolTag(row.icon))
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(row.selected ? $r('app.color.brand_text') : $r('sys.color.font_tertiary'))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(5)
        .backgroundColor(row.selected ? '#18477EFF' : $r('app.color.button_container_background'))
      Text(row.name)
        .fontSize(13)
        .fontWeight(row.selected ? FontWeight.Medium : FontWeight.Normal)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor(row.selected ? $r('app.color.brand_text') : $r('sys.color.font_primary'))
      if (row.testing) {
        LoadingProgress().width(14).height(14)
      } else {
        Text(this.delayText(row))
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.delayColor(row))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor($r('app.color.button_container_background'))
          .onClick(() => {
            this.markInnerClick();
            this.vm.testDelay(row.name, row.group);
          })
      }
      if (row.selected) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(14)
          .fontColor([$r('app.color.brand')])
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 44 })
    .padding({ left: 10, right: 14, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(row.selected ? $r('app.color.selected_background') : Color.Transparent)
    .onClick(() => {
      this.nodeSelect(row.group, row.name);
    })
  }

  /** 延迟颜色：不可用灰 / 超时红 / 陈旧弱化 / 新鲜按阈值绿黄红。 */
  delayColor(row: HomeProxyListRow): ResourceColor {
    const state = row.delayState;
    if (state === 'unknown' || state === 'stale') {
      return $r('sys.color.font_secondary');
    }
    if (state === 'timeout' || state === 'error') {
      return $r('app.color.error');
    }
    const delay = row.delay;
    if (delay === undefined) {
      return $r('sys.color.font_secondary');
    }
    if (delay <= DELAY_GOOD_MS) {
      return $r('app.color.success');
    }
    if (delay <= DELAY_FAIR_MS) {
      return $r('app.color.warning');
    }
    return $r('app.color.error');
  }
}
