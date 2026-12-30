import { showClashToast } from '../common/ClashPopup';
// ConnectionsPage：独立底部导航栏“连接”页。
// 只展示实时连接情况与单条详情（网络诊断已拆分至工具页 DiagnosticsPage）。
//
// 数据口径与错误处理：
// - 连接列表/计数只来自内核 /connections（本地控制通道）；
// - 刷新失败/短错/内核未连接时必须保留上次列表与计数并标记 stale，绝不清空；
// - 关闭单条/全部是用户显式操作，成功后才收缩本地列表；失败只提示错误，不动列表。

import { immersiveRootTitle, ROOT_TITLE_HEIGHT } from '../common/ImmersiveDestinationTitle';
import { EdgeToEdgeScroll, ScrollInsets } from '../common/EdgeToEdgeScroll';
import { isWidePhoneBreakpoint } from '../common/breakpoint/BreakPointSystem2D';
import { ClashClient, ClashClientState, ConnectionInfo, I18n, RpcMethod } from 'proxy_core';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { maskHost } from '../service/DiagSanitize';
import { ConnectionListStore } from '../viewmodel/ProxyViewModel';

@Component
export struct ConnectionsPage {
  private readonly rootTitle: NavigationTitleOptions = immersiveRootTitle();
  private readonly refreshIcon: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.arrow_clockwise'));
  private client: ClashClient = ClashClient.getInstance();
  private store: ConnectionListStore = new ConnectionListStore();
  @StorageLink('currentWidthBreakpoint') widthBp: number = 1;
  @Prop @Watch('onActiveChanged') active: boolean = false;
  @Prop dockClearance: number = 0;
  @State private scrollInsets: ScrollInsets = { top: 0, bottom: 0 };
  private readonly edgeToEdge = new EdgeToEdgeScroll((insets: ScrollInsets): void => { this.scrollInsets = insets; });

  @State items: ConnectionInfo[] = [];
  @State selectedItem: ConnectionInfo | null = null;
  @State detailSheetOpen: boolean = false;
  @State lastError: string = '';
  @State errorAt: string = '';
  @State stale: boolean = false;
  @State loaded: boolean = false;
  @State kernelConnected: boolean = false;
  @State lastSuccessAt: number = 0;
  @State totalUp: number = 0;
  @State totalDown: number = 0;
  @StorageLink('ClashH.appForeground') @Watch('syncVisibility') appForeground: boolean = true;
  private pageShown: boolean = false;
  private timer: number = -1;
  /** 刷新失败后的退避截止时间：避免每秒都打 RPC，同时保持自动重试。 */
  private nextRetryAt: number = 0;

  aboutToAppear(): void {
    this.setPageShown(this.active);
  }

  onActiveChanged(): void {
    this.setPageShown(this.active);
  }

  private setPageShown(shown: boolean): void {
    this.pageShown = shown;
    this.syncVisibility();
  }

  syncVisibility(): void {
    if (this.pageShown && this.appForeground) {
      if (this.timer < 0) {
        void this.refresh();
        this.timer = setInterval(() => { void this.refresh(); }, 1000);
      }
    } else if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  aboutToDisappear(): void {
    this.setPageShown(false);
    this.detailSheetOpen = false;
    this.selectedItem = null;
  }

  private syncFromStore(): void {
    this.items = this.store.state.connections;
    this.stale = this.store.state.stale;
    this.loaded = this.store.state.loaded;
    this.lastSuccessAt = this.store.state.lastSuccessAt;
    let up = 0;
    let down = 0;
    for (let i = 0; i < this.items.length; i++) {
      up += this.items[i].upload;
      down += this.items[i].download;
    }
    this.totalUp = up;
    this.totalDown = down;
    // 如果详情弹窗正打开，实时同步该连接的最新流量计数。
    if (this.detailSheetOpen && this.selectedItem !== null) {
      const latest = this.items.find((c: ConnectionInfo) => c.id === this.selectedItem?.id);
      if (latest !== undefined) {
        this.selectedItem = latest;
      }
    }
  }

  private refreshManually(): void {
    this.nextRetryAt = 0;
    void this.refresh();
  }

  async refresh(): Promise<void> {
    if (!this.pageShown || !this.appForeground) return;
    this.kernelConnected = this.client.getState() === ClashClientState.Connected;
    if (!this.kernelConnected) {
      // 内核未连接不是“零连接”：保留上次列表，标记 stale，重连后自动刷新。
      this.store.failLoad(I18n.t('core_not_connected'));
      this.syncFromStore();
      return;
    }
    if (Date.now() < this.nextRetryAt) {
      return;
    }
    if (!this.store.beginLoad()) {
      return;
    }
    try {
      const raw = await this.client.request(RpcMethod.QueryConnections);
      this.store.applySnapshot(raw, Date.now());
      this.lastError = '';
      this.errorAt = '';
      this.nextRetryAt = 0;
    } catch (error) {
      // 真实连接失败必须展示出来（带时间，标题栏可手动刷新），但保留上次列表与计数。
      this.lastError = I18n.t('connections_refresh_failed', (error as Error).message);
      this.errorAt = this.clockTime();
      this.store.failLoad(this.lastError);
      this.nextRetryAt = Date.now() + 3000;
    }
    this.syncFromStore();
  }

  async closeAll(): Promise<void> {
    if (this.client.getState() !== ClashClientState.Connected) {
      this.toast(I18n.t('core_not_connected'));
      return;
    }
    try {
      await this.client.request(RpcMethod.ClearConnections);
      // 用户显式关闭全部成功：先收缩本地列表与计数，再刷新对齐内核。
      this.store.markCleared(Date.now());
      this.detailSheetOpen = false;
      this.selectedItem = null;
      this.lastError = '';
      this.errorAt = '';
      this.nextRetryAt = 0;
      this.syncFromStore();
      this.toast(I18n.t('connections_closed_all'));
      await this.refresh();
    } catch (error) {
      this.lastError = I18n.t('connections_close_all_failed', (error as Error).message);
      this.errorAt = this.clockTime();
      this.toast(this.lastError);
    }
  }

  async closeOne(id: string): Promise<void> {
    if (this.client.getState() !== ClashClientState.Connected) {
      this.toast(I18n.t('core_not_connected'));
      return;
    }
    try {
      await this.client.request(RpcMethod.CloseConnection, [id]);
      // 关闭成功才移除该条；后续刷新失败也保留“已关闭”的本地事实。
      this.store.removeOne(id);
      if (this.selectedItem?.id === id) {
        this.detailSheetOpen = false;
        this.selectedItem = null;
      }
      this.syncFromStore();
      this.toast(I18n.t('connections_closed_one'));
      await this.refresh();
    } catch (error) {
      this.lastError = I18n.t('connections_close_one_failed', (error as Error).message);
      this.errorAt = this.clockTime();
      this.toast(this.lastError);
    }
  }

  private openDetail(item: ConnectionInfo): void {
    this.selectedItem = item;
    this.detailSheetOpen = true;
  }

  private clockTime(): string {
    const date = new Date();
    const pad = (value: number): string => value < 10 ? '0' + value : String(value);
    return pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds());
  }

  private lastSuccessText(): string {
    if (this.lastSuccessAt <= 0) {
      return '';
    }
    const date = new Date(this.lastSuccessAt);
    const pad = (value: number): string => value < 10 ? '0' + value : String(value);
    return I18n.t('diag_last_success', pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds()));
  }

  private emptyTitle(): string {
    if (!this.kernelConnected) {
      return I18n.t('connections_empty_core_down');
    }
    if (this.lastError.length > 0 && !this.loaded) {
      return I18n.t('connections_empty_load_failed');
    }
    return I18n.t('connections_empty_none');
  }

  private toast(message: string | Resource): void {
    try {
      showClashToast(this.getUIContext(), message);
    } catch (error) {
      console.warn('[ConnectionsPage] 显示提示失败: ' + (error as Error).message);
    }
  }

  host(item: ConnectionInfo): string {
    return item.metadata.host || item.metadata.sniffHost || item.metadata.destinationIP || '--';
  }

  destinationAddress(item: ConnectionInfo): string {
    const ip = item.metadata.destinationIP || '--';
    const port = item.metadata.destinationPort || '';
    return port.length > 0 ? ip + ':' + port : ip;
  }

  sourceAddress(item: ConnectionInfo): string {
    const ip = item.metadata.sourceIP || '--';
    const port = item.metadata.sourcePort || '';
    return port.length > 0 ? ip + ':' + port : ip;
  }

  chainSummary(item: ConnectionInfo): string {
    if (!item.chains || item.chains.length === 0) return '--';
    return item.chains.slice().reverse().join(' → ');
  }

  rulePayload(item: ConnectionInfo): string {
    if (!item.rulePayload) {
      return '--';
    }
    // 规则匹配值常为域名/IP，展示时只保留脱敏形状。
    return maskHost(item.rulePayload);
  }

  startTime(item: ConnectionInfo): string {
    return item.start.length >= 19 ? item.start.substring(11, 19) : item.start;
  }

  formatBytes(b: number): string {
    if (b < 1024) return b + ' B';
    if (b < 1024 * 1024) return (b / 1024).toFixed(1) + ' KB';
    if (b < 1024 * 1024 * 1024) return (b / 1024 / 1024).toFixed(1) + ' MB';
    return (b / 1024 / 1024 / 1024).toFixed(2) + ' GB';
  }

  build() {
    Navigation() {
      this.ConnectionsRoot()
    }
    .mode(NavigationMode.Stack)
    .title($r('app.string.tab_connections'), this.rootTitle)
    .titleMode(NavigationTitleMode.Mini)
    .menus([{
      value: $r('app.string.common_refresh'),
      symbolIcon: this.refreshIcon,
      isEnabled: this.kernelConnected,
      action: () => { this.refreshManually(); }
    }])
    .hideBackButton(true)
    .hideToolBar(true)
    .width('100%').height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
    .bindSheet($$this.detailSheetOpen, this.ConnectionDetailSheet(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: $r('sys.color.background_secondary'),
      onDisappear: () => {
        this.detailSheetOpen = false;
        this.selectedItem = null;
      }
    })
  }

  @Builder
  private ConnectionsRoot() {
    Stack({ alignContent: Alignment.Top }) {
      List({ space: 8 }) {
        ListItem() {
          this.SummaryCard()
        }
        if (this.lastError.length > 0) {
          ListItem() {
            this.ErrorCard()
          }
        }
        if (this.stale && this.items.length > 0) {
          ListItem() {
            Text(I18n.t('connections_stale_banner', this.lastSuccessText()))
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
              .padding({ left: 4, right: 4 })
          }
        }
        if (this.items.length === 0) {
          ListItem() {
            Column({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.connection'))
                .fontSize(30)
                .fontColor([$r('sys.color.font_tertiary')])
              Text(this.emptyTitle())
                .fontSize(14)
                .fontColor($r('sys.color.font_secondary'))
                .textAlign(TextAlign.Center)
              if (this.lastSuccessAt > 0 && !this.loaded) {
                Text(this.lastSuccessText())
                  .fontSize(11)
                  .fontColor($r('sys.color.font_tertiary'))
              }
            }
            .width('100%')
            .padding({ top: 44, bottom: 44, left: 16, right: 16 })
            .alignItems(HorizontalAlign.Center)
          }
        } else {
          ForEach(this.items, (item: ConnectionInfo) => {
            ListItem() {
              this.ConnectionCard(item)
            }
          }, (item: ConnectionInfo) => item.id)
        }
      }
      .width('100%')
      .height(LayoutPolicy.matchParent)
      .constraintSize({ maxWidth: 840 })
      .padding({
        left: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12,
        right: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12
      })
      .contentStartOffset(ROOT_TITLE_HEIGHT + this.scrollInsets.top + 8)
      .contentEndOffset(this.dockClearance + this.scrollInsets.bottom)
      .scrollBar(BarState.Off)
      .clipContent(ContentClipMode.BOUNDARY)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureScroll(area); })
    }
    .width('100%').height('100%')
    .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureSafe(area); })
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  private SummaryCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text($r('app.string.connections_summary_active'))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
          Text(String(this.items.length))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Column({ space: 2 }) {
          Text($r('app.string.home_upload'))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
          Text(this.formatBytes(this.totalUp))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.speed_up_icon'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Column({ space: 2 }) {
          Text($r('app.string.home_download'))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
          Text(this.formatBytes(this.totalDown))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.speed_down_icon'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        if (this.items.length > 0) {
          Button($r('app.string.connections_close_all'))
            .type(ButtonType.Capsule)
            .height(30)
            .fontSize(12)
            .fontColor($r('app.color.error'))
            .backgroundColor('#14E84026')
            .padding({ left: 12, right: 12 })
            .onClick(() => { void this.closeAll(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .padding(14)
    .width('100%')
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_primary'))
  }

  @Builder
  private ErrorCard() {
    Column({ space: 4 }) {
      Text($r('app.string.connections_recent_failure', this.errorAt))
        .fontSize(11).fontColor($r('app.color.error')).width('100%')
      Text(this.lastError)
        .fontSize(12).fontColor($r('sys.color.font_primary')).width('100%')
    }
    .padding(12).width('100%').alignItems(HorizontalAlign.Start)
    .backgroundColor($r('sys.color.comp_background_primary')).borderRadius(12)
  }

  @Builder
  private ConnectionCard(item: ConnectionInfo) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(this.host(item))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(item.metadata.network.toUpperCase())
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.brand_text'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
          .backgroundColor('#14477EFF')
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        Text(this.chainSummary(item))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (item.rule && item.rule.length > 0) {
          Text(item.rule)
            .fontSize(10)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(6)
            .backgroundColor($r('sys.color.background_secondary'))
            .maxLines(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 10 }) {
        Text('↑ ' + this.formatBytes(item.upload))
          .fontSize(11)
          .fontColor($r('app.color.speed_up_icon'))
        Text('↓ ' + this.formatBytes(item.download))
          .fontSize(11)
          .fontColor($r('app.color.speed_down_icon'))
        Blank()
        Text(this.startTime(item))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .width('100%')
    .backgroundColor($r('sys.color.comp_background_primary'))
    .borderRadius(14)
    .onClick(() => { this.openDetail(item); })
  }

  @Builder
  private ConnectionDetailSheet() {
    if (this.selectedItem !== null) {
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 4 }) {
            Text($r('app.string.connections_detail_title'))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
            Text(this.host(this.selectedItem))
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 0 }) {
            this.SheetDetailRow($r('app.string.connections_detail_type'),
              this.selectedItem.metadata.network.toUpperCase() + ' / ' + (this.selectedItem.metadata.type || '--'))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_chain'), this.chainSummary(this.selectedItem))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_rule'), this.selectedItem.rule || 'MATCH')
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_match'), this.rulePayload(this.selectedItem))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_dest'), this.destinationAddress(this.selectedItem))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_source'), this.sourceAddress(this.selectedItem))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_process'),
              this.selectedItem.metadata.process || this.selectedItem.metadata.inboundName || '--')
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_start'), this.startTime(this.selectedItem))
            this.SheetDivider()
            this.SheetDetailRow($r('app.string.connections_detail_traffic'),
              '↑ ' + this.formatBytes(this.selectedItem.upload) + '   ↓ ' + this.formatBytes(this.selectedItem.download))
          }
          .width('100%')
          .backgroundColor($r('sys.color.comp_background_primary'))
          .borderRadius(14)
          .clip(true)

          Button($r('app.string.connections_close_one'))
            .width('100%')
            .height(42)
            .type(ButtonType.Capsule)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .backgroundColor('#14E84026')
            .fontColor($r('app.color.error'))
            .onClick(() => {
              if (this.selectedItem !== null) {
                void this.closeOne(this.selectedItem.id);
              }
            })
        }
        .padding({ left: 16, right: 16, top: 8, bottom: 24 })
        .width('100%')
      }
      .width('100%')
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  private SheetDivider() {
    Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5).margin({ left: 14, right: 14 })
  }

  @Builder
  private SheetDetailRow(label: ResourceStr, value: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .width(78)
      Text(value)
        .fontSize(13)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
        .textAlign(TextAlign.End)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
  }
}
