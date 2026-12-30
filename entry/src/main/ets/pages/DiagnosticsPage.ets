import { showClashToast } from '../common/ClashPopup';
// DiagnosticsPage：独立网络诊断页（位于工具页“诊断”分组）。
// 只读优先：不修改任何内核或 VPN 状态；诊断报告严格采用白名单字段预览后再复制/分享。

import { immersiveRootTitle, ROOT_TITLE_HEIGHT } from '../common/ImmersiveDestinationTitle';
import { EdgeToEdgeScroll, ScrollInsets } from '../common/EdgeToEdgeScroll';
import { ClashClient, ClashClientState, ConnectionInfo, I18n, RpcMethod } from 'proxy_core';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import bundleManager from '@ohos.bundle.bundleManager';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { diagnosticSnapshot } from '../service/DiagnosticSnapshot';
import { isOwnVpnActive } from '../service/VpnNetworkStatus';
import { parseConnections } from '../viewmodel/ProxyViewModel';

interface TunnelStateResponse {
  running: boolean;
  profileId?: string;
}

interface DiagCheck {
  label: string;
  ok: boolean | null;
  detail: string;
}

interface ConnectionSummary {
  count: number;
  uploadBytes: number;
  downloadBytes: number;
  stale: boolean;
}

@Component
export struct DiagnosticsPage {
  @Prop pageOpacity: number = 1;
  private destinationTitle: NavigationTitleOptions = immersiveRootTitle();
  @State private scrollInsets: ScrollInsets = { top: 0, bottom: 0 };
  private readonly edgeToEdge = new EdgeToEdgeScroll((insets: ScrollInsets): void => { this.scrollInsets = insets; });
  private client: ClashClient = ClashClient.getInstance();
  @State checks: DiagCheck[] = [];
  @State checking: boolean = false;
  @State checksAt: string = '';
  @State reportPreview: string = '';
  @State reportBuilding: boolean = false;
  @StorageLink('ClashH.appForeground') appForeground: boolean = true;
  private pageShown: boolean = false;

  private setPageShown(shown: boolean): void {
    this.pageShown = shown;
  }

  aboutToDisappear(): void {
    this.setPageShown(false);
    this.reportPreview = '';
  }

  private async queryConnectionSummary(): Promise<ConnectionSummary> {
    if (this.client.getState() !== ClashClientState.Connected) {
      return { count: 0, uploadBytes: 0, downloadBytes: 0, stale: true };
    }
    try {
      const raw = await this.client.request(RpcMethod.QueryConnections, [], 5000);
      const parsed = parseConnections(raw);
      let up = 0;
      let down = 0;
      parsed.connections.forEach((item: ConnectionInfo) => {
        up += item.upload;
        down += item.download;
      });
      return { count: parsed.connections.length, uploadBytes: up, downloadBytes: down, stale: false };
    } catch (_) {
      return { count: 0, uploadBytes: 0, downloadBytes: 0, stale: true };
    }
  }

  // 用户触发的基础检查：每一步都是真实查询，结果即时展示。
  // 只读优先：不修改任何内核/VPN 状态。
  async runChecks(): Promise<void> {
    if (this.checking) {
      return;
    }
    this.checking = true;
    const results: DiagCheck[] = [];
    try {
      const active = await isOwnVpnActive();
      results.push(active === true
        ? { label: I18n.t('diag_check_vpn_interface'), ok: true, detail: I18n.t('diag_vpn_registered') }
        : active === false
          ? { label: I18n.t('diag_check_vpn_interface'), ok: false, detail: I18n.t('diag_vpn_unregistered') }
          : { label: I18n.t('diag_check_vpn_interface'), ok: null, detail: I18n.t('diag_vpn_query_failed') });
    } catch (error) {
      results.push({
        label: I18n.t('diag_check_vpn_interface'), ok: null,
        detail: I18n.t('diag_query_error', (error as Error).message)
      });
    }
    const linked = this.client.getState() === ClashClientState.Connected;
    results.push(linked
      ? { label: I18n.t('diag_check_core'), ok: true, detail: I18n.t('diag_core_connected') }
      : { label: I18n.t('diag_check_core'), ok: false, detail: I18n.t('core_not_connected') });
    if (linked) {
      try {
        const raw = await this.client.request(RpcMethod.QueryTunnelState, [], 5000);
        const state = JSON.parse(raw) as TunnelStateResponse;
        // 只展示 running 布尔态：profileId 是内部标识，节点名/目的地一律不进诊断。
        results.push(state.running
          ? { label: I18n.t('diag_check_tunnel'), ok: true, detail: I18n.t('diag_tunnel_running') }
          : { label: I18n.t('diag_check_tunnel'), ok: false, detail: I18n.t('diag_tunnel_stopped') });
      } catch (error) {
        results.push({
          label: I18n.t('diag_check_tunnel'), ok: null,
          detail: I18n.t('diag_query_failed', (error as Error).message)
        });
      }
    } else {
      results.push({ label: I18n.t('diag_check_tunnel'), ok: null, detail: I18n.t('diag_tunnel_unavailable') });
    }
    const summary = await this.queryConnectionSummary();
    results.push({
      label: I18n.t('diag_check_connections'),
      ok: null,
      detail: I18n.t('diag_connections_summary', summary.count, this.formatBytes(summary.uploadBytes), this.formatBytes(summary.downloadBytes))
    });
    if (summary.stale && linked) {
      results.push({ label: I18n.t('diag_check_connection_list'), ok: null, detail: I18n.t('diag_stale_previous') });
    }
    this.checks = results;
    this.checksAt = this.clockTime();
    this.checking = false;
  }

  // 先生成固定字段预览；复制/分享只能使用当前预览，绝不导出原始错误或日志。
  async previewReport(): Promise<void> {
    if (this.reportBuilding) return;
    this.reportBuilding = true;
    this.reportPreview = '';
    try {
      let appVersion = '';
      try {
        const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
        appVersion = info.versionName + ' (' + String(info.versionCode) + ')';
      } catch (_) {}
      const active = await isOwnVpnActive().catch((): boolean | null => null);
      const summary = await this.queryConnectionSummary();
      const snapshot = diagnosticSnapshot({
        appVersion,
        vpnActive: active,
        coreConnected: this.client.getState() === ClashClientState.Connected,
        connectionCount: summary.count,
        uploadBytes: summary.uploadBytes,
        downloadBytes: summary.downloadBytes,
        stale: summary.stale
      });
      if (this.pageShown && this.appForeground) this.reportPreview = snapshot;
    } finally {
      this.reportBuilding = false;
    }
  }

  async copyReport(): Promise<void> {
    if (!this.reportPreview) return;
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportPreview));
      this.toast($r('app.string.diag_copy_ok'));
    } catch (_) {
      this.toast(I18n.t('experience_export_failed'));
    }
  }

  async shareReport(): Promise<void> {
    if (!this.reportPreview) return;
    try {
      const data = new systemShare.SharedData({
        utd: uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
        title: I18n.t('diag_report_title'),
        content: this.reportPreview
      });
      const controller = new systemShare.ShareController(data);
      await controller.show(this.getUIContext().getHostContext() as common.UIAbilityContext, {
        anchor: 'diagnosticShare',
        previewMode: systemShare.SharePreviewMode.DETAIL,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
    } catch (_) {
      this.toast(I18n.t('experience_export_failed'));
    }
  }

  private clockTime(): string {
    const date = new Date();
    const pad = (value: number): string => value < 10 ? '0' + value : String(value);
    return pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds());
  }

  private toast(message: string | Resource): void {
    try {
      showClashToast(this.getUIContext(), message);
    } catch (error) {
      console.warn('[DiagnosticsPage] 显示提示失败: ' + (error as Error).message);
    }
  }

  private formatBytes(b: number): string {
    if (b < 1024) return b + ' B';
    if (b < 1024 * 1024) return (b / 1024).toFixed(1) + ' KB';
    return (b / 1024 / 1024).toFixed(1) + ' MB';
  }

  private checkColor(ok: boolean | null): ResourceColor {
    if (ok === true) return $r('app.color.success');
    if (ok === false) return $r('app.color.error');
    return $r('sys.color.font_tertiary');
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 10 }) {
              Row() {
                Text($r('app.string.diag_section_title'))
                  .fontSize(14).fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_primary')).layoutWeight(1)
                if (this.checksAt.length > 0) {
                  Text(this.checksAt).fontSize(11).fontColor($r('sys.color.font_tertiary'))
                }
              }.width('100%')

              ForEach(this.checks, (check: DiagCheck) => {
                Row({ space: 8 }) {
                  Text('●').fontSize(11).fontColor(this.checkColor(check.ok))
                  Text(check.label).fontSize(13).fontColor($r('sys.color.font_secondary')).width(96)
                  Text(check.detail).fontSize(13).fontColor($r('sys.color.font_primary')).layoutWeight(1)
                }.width('100%')
              }, (check: DiagCheck) => check.label)

              if (this.checks.length === 0) {
                Text($r('app.string.diag_hint'))
                  .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
              }

              Row({ space: 8 }) {
                Button(this.checking ? $r('app.string.diag_checking') : $r('app.string.diag_run_checks'))
                  .height(36).fontSize(13).type(ButtonType.Capsule).layoutWeight(1)
                  .enabled(!this.checking)
                  .onClick(() => { void this.runChecks(); })
                Button($r('app.string.experience_preview'))
                  .height(36).fontSize(13).type(ButtonType.Capsule).layoutWeight(1)
                  .backgroundColor($r('app.color.button_container_background'))
                  .fontColor($r('sys.color.font_primary'))
                  .enabled(!this.reportBuilding)
                  .onClick(() => { void this.previewReport(); })
              }.width('100%').padding({ top: 4 })
            }
            .padding(14).width('100%')
            .backgroundColor($r('sys.color.comp_background_primary')).borderRadius(16)

            if (this.reportPreview.length > 0) {
              Column({ space: 10 }) {
                Text($r('app.string.experience_preview_hint'))
                  .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
                Text(this.reportPreview)
                  .fontSize(12).fontColor($r('sys.color.font_primary'))
                  .copyOption(CopyOptions.None).width('100%')
                  .padding(10).borderRadius(10)
                  .backgroundColor($r('sys.color.background_secondary'))
                Row({ space: 8 }) {
                  Button($r('app.string.diag_copy_report')).layoutWeight(1).constraintSize({ minHeight: 40 })
                    .onClick(() => { void this.copyReport(); })
                  Button($r('app.string.experience_share')).id('diagnosticShare').layoutWeight(1).constraintSize({ minHeight: 40 })
                    .onClick(() => { void this.shareReport(); })
                  Button($r('app.string.experience_close_preview')).layoutWeight(1).constraintSize({ minHeight: 40 })
                    .backgroundColor($r('app.color.button_container_background'))
                    .fontColor($r('sys.color.font_primary'))
                    .onClick(() => { this.reportPreview = ''; })
                }.width('100%')
              }
              .padding(14).width('100%')
              .backgroundColor($r('sys.color.comp_background_primary')).borderRadius(16)
            }
          }
          .padding({ left: 12, right: 12, top: ROOT_TITLE_HEIGHT + this.scrollInsets.top + 12,
            bottom: this.scrollInsets.bottom + 24 })
          .width('100%').constraintSize({ maxWidth: 840 }).alignItems(HorizontalAlign.Start)
        }
        .width(LayoutPolicy.matchParent).height(LayoutPolicy.matchParent)
        .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
        .align(Alignment.Top)
        .scrollBar(BarState.Off).clipContent(ContentClipMode.BOUNDARY)
        .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureScroll(area); })
      }
      .width('100%').height('100%')
      .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureSafe(area); })
    }
    .onShown(() => this.setPageShown(true))
    .onHidden(() => this.setPageShown(false))
    .title($r('app.string.diag_section_title'), this.destinationTitle)
    .opacity(this.pageOpacity)
    .hideBackButton(false)
    .width('100%').height('100%').backgroundColor($r('sys.color.background_secondary'))
  }
}
