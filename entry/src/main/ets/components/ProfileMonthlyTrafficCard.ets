// 首页 C「本月流量」卡片：按配置展示本设备账本的月累计。
//
// 与账本的关系：
// - 行数据来自扩展进程单写的月账本（经 TrafficSessionService 快照或只读投影）；
// - 行 union 当前配置：删掉配置后，账本里的历史行仍以占位名显示且计入总额，
//   总额由账本行直接求和，不依赖 ProfileRepository 仍能返回该配置；
// - 配置列表读取失败时仍显示总额（行名退化为占位名），不隐藏已记账数据；
// - 跨月采样缺口（gaps）单独提示，不摊进任何配置行。
import { common } from '@kit.AbilityKit';
import { I18n, Profile } from 'proxy_core';
import { ProfileRepository } from '../service/ProfileRepository';
import {
  MonthlyProfileTraffic,
  MonthlyTrafficDisplayRow,
  MonthlyTrafficGap,
  MonthlyTrafficProfileRef,
  monthlyGapTotals,
  monthlyTrafficDisplayRows,
  monthlyTrafficTotals
} from '../service/MonthlyTrafficRecorder';

@Component
export struct ProfileMonthlyTrafficSection {
  @Prop @Watch('onActiveChanged') active: boolean = true;
  @State rows: MonthlyTrafficDisplayRow[] = [];
  @Prop month: string = '';
  @Prop @Watch('updateRows') monthly: MonthlyProfileTraffic[] = [];
  @Prop @Watch('updateRows') gaps: MonthlyTrafficGap[] = [];
  @State profilesLoaded: boolean = false;
  @State totalBytes: number = 0;
  @State gapBytes: number = 0;
  @State private expanded: boolean = false;
  private mounted: boolean = false;
  private reloadId: number = 0;
  private profiles: Profile[] = [];
  private retiredProfiles: MonthlyTrafficProfileRef[] = [];

  aboutToAppear(): void {
    this.mounted = true;
    this.onActiveChanged();
    this.updateRows();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.onActiveChanged();
  }

  onActiveChanged(): void {
    if (!this.mounted || !this.active) {
      this.reloadId++;
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const id = ++this.reloadId;
    void this.loadProfiles(context, id);
  }

  private async loadProfiles(context: common.UIAbilityContext, id: number): Promise<void> {
    try {
      const store = await new ProfileRepository(context).list();
      if (!this.mounted || !this.active || id !== this.reloadId) return;
      this.profiles = store.profiles;
      this.retiredProfiles = Array.isArray(store.retiredTrafficProfiles) ? store.retiredTrafficProfiles : [];
      this.profilesLoaded = true;
      this.updateRows();
    } catch (_) {
      if (this.mounted && this.active && id === this.reloadId) {
        this.profilesLoaded = false;
        this.updateRows();
      }
    }
  }

  /** 账本行 union 当前配置；已删除配置显示占位名但字节仍计入总额。 */
  private updateRows(): void {
    const refs: MonthlyTrafficProfileRef[] = this.profiles.map((profile: Profile): MonthlyTrafficProfileRef => {
      const ref: MonthlyTrafficProfileRef = { uid: profile.uid, name: profile.name };
      return ref;
    });
    // 成功读取空库也意味着历史配置已删除，而不是「配置信息不可用」。
    const unknownLabel: string = this.profilesLoaded
      ? I18n.t('profile_deleted_label') : I18n.t('profile_unavailable_label');
    const next: MonthlyTrafficDisplayRow[] = monthlyTrafficDisplayRows(this.monthly, refs, unknownLabel,
      this.profilesLoaded ? this.retiredProfiles : [], I18n.t('profile_deleted_suffix'));
    const totals = monthlyTrafficTotals(this.monthly);
    const gapTotals = monthlyGapTotals(this.gaps);
    this.totalBytes = Math.min(Number.MAX_SAFE_INTEGER, totals.up + totals.down);
    this.gapBytes = Math.min(Number.MAX_SAFE_INTEGER, gapTotals.up + gapTotals.down);
    if (!this.sameRows(next)) {
      this.rows = next;
    }
  }

  private sameRows(next: MonthlyTrafficDisplayRow[]): boolean {
    if (next.length !== this.rows.length) return false;
    for (let i = 0; i < next.length; i++) {
      const before: MonthlyTrafficDisplayRow = this.rows[i];
      const row: MonthlyTrafficDisplayRow = next[i];
      if (before.profileId !== row.profileId || before.name !== row.name ||
        before.known !== row.known || before.upload !== row.upload || before.download !== row.download) {
        return false;
      }
    }
    return true;
  }

  private formatBytes(bytes: number): string {
    const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    let value = Math.max(0, Number.isFinite(bytes) ? bytes : 0);
    let unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return (unit === 0 ? value.toFixed(0) : value.toFixed(value < 10 ? 2 : 1)) + ' ' + units[unit];
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text($r('app.string.profile_monthly_title'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        if (this.month.length > 0) {
          Text(this.month)
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(6)
            .backgroundColor($r('app.color.button_container_background'))
        }
        Blank()
        if (this.month.length > 0) {
          Text(this.formatBytes(this.totalBytes))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.brand_text'))
            .maxLines(1)
        }
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
          .rotate({ angle: this.expanded ? 90 : 0 })
      }
      .width('100%')
      .constraintSize({ minHeight: 28 })
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.expanded = !this.expanded;
      })

      if (this.expanded) {
        Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5)
        if (this.month.length === 0) {
          Text($r('app.string.profile_monthly_loading'))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        } else if (this.rows.length === 0) {
          Text($r('app.string.profile_monthly_empty'))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        } else {
          Column({ space: 2 }) {
            ForEach(this.rows, (row: MonthlyTrafficDisplayRow) => {
              Row({ space: 10 }) {
                Text(row.name)
                  .layoutWeight(1)
                  .fontSize(13)
                  .fontColor($r('sys.color.font_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.formatBytes(row.upload + row.download))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_secondary'))
                  .maxLines(1)
              }
              .width('100%')
              .constraintSize({ minHeight: 34 })
              .accessibilityGroup(true)
            }, (row: MonthlyTrafficDisplayRow): string =>
              row.profileId + ':' + row.name + ':' + row.known + ':' + row.upload + ':' + row.download)
          }
          .width('100%')
        }
        if (this.gapBytes > 0) {
          Text($r('app.string.profile_monthly_gap_text', this.formatBytes(this.gapBytes)))
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
        }
        Text($r('app.string.profile_monthly_reset'))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }
}
