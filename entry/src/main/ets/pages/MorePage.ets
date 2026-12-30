// MorePage：工具页主体及其内部子导航。Dock 由最外层 Index 统一持有。
//
// v0.2.0 重组：诊断优先——连接详情 / 请求记录 / 日志 / 资源归入“诊断”组并置顶；
// 设置与关于收拢为“应用”组。路由名（ToolRoute）保持不变，外部深链接与卡片
// router 行为不受影响。
// 约定：DNS / 端口 / 国内直连只在设置页中维护，工具页各子页
// 不再重复；流量总览归首页，本页不设流量入口。桌面卡片与后台通知由系统侧保持，
// 本页不做占位开关，只在页脚说明状态入口。

import { PageFade } from '../common/PageTransition';
import { immersiveRootTitle, observeDestinationVisibility, ROOT_TITLE_HEIGHT } from '../common/ImmersiveDestinationTitle';
import { DiagnosticsPage } from './DiagnosticsPage';
import { LogsPage } from './LogsPage';
import { RequestsPage } from './RequestsPage';
import { ResourcesPage } from './ResourcesPage';
import { SettingsPage } from './SettingsPage';
import { AboutPage } from './AboutPage';
import { BackupPage } from './BackupPage';
import { EdgeToEdgeScroll, ScrollInsets } from '../common/EdgeToEdgeScroll';
import { isWidePhoneBreakpoint } from '../common/breakpoint/BreakPointSystem2D';

// 工具子页路由名。
type ToolRoute = 'diagnostics' | 'logs' | 'requests' | 'resources' | 'settings' | 'about' | 'backup';

// 入口项
interface MoreItem {
  icon: Resource;
  title: Resource;
  desc: Resource;
  route: ToolRoute;
}

interface MoreGroup {
  key: string;
  title: ResourceStr;
  items: MoreItem[];
}

@Component
export struct MorePage {
  @StorageLink('currentWidthBreakpoint') widthBp: number = 1;
  @State private scrollInsets: ScrollInsets = { top: 0, bottom: 0 };
  private readonly edgeToEdge = new EdgeToEdgeScroll((insets: ScrollInsets): void => { this.scrollInsets = insets; });
  @Prop dockClearance: number = 0;
  private readonly rootTitle: NavigationTitleOptions = immersiveRootTitle();
  @State private pageFade: PageFade = new PageFade();
  private pathStack: NavPathStack = new NavPathStack();
  onDestinationVisibilityChanged: (visible: boolean) => void = () => {};

  private groups: MoreGroup[] = [
    {
      key: 'diagnostics',
      title: $r('app.string.tools_group_diagnostics'),
      items: [
        { icon: $r('sys.symbol.doc_text_badge_magnifyingglass'), title: $r('app.string.diag_section_title'), desc: $r('app.string.tools_diagnostics_desc'), route: 'diagnostics' },
        { icon: $r('sys.symbol.paperplane_fill'), title: $r('app.string.requests_title'), desc: $r('app.string.tools_requests_desc'), route: 'requests' },
        { icon: $r('sys.symbol.doc_text'), title: $r('app.string.logs_title'), desc: $r('app.string.tools_logs_desc'), route: 'logs' },
        { icon: $r('sys.symbol.archivebox_fill'), title: $r('app.string.resources_title'), desc: $r('app.string.tools_resources_desc'), route: 'resources' },
      ]
    },
    {
      key: 'app',
      title: $r('app.string.tools_group_app'),
      items: [
        { icon: $r('sys.symbol.gearshape_fill'), title: $r('app.string.settings_page_title'), desc: $r('app.string.tools_settings_desc'), route: 'settings' },
        { icon: $r('sys.symbol.archivebox_fill'), title: $r('app.string.backup_title'), desc: $r('app.string.backup_entry_description'), route: 'backup' },
        { icon: $r('sys.symbol.info_circle_fill'), title: $r('app.string.about_title'), desc: $r('app.string.tools_about_desc'), route: 'about' },
      ]
    }
  ];

  aboutToAppear(): void {
    observeDestinationVisibility(this.pathStack, this.onDestinationVisibilityChanged);
  }

  build() {
    Navigation(this.pathStack) {
      this.ToolRoot()
    }
    .mode(NavigationMode.Stack)
    .customNavContentTransition((from: NavContentInfo, to: NavContentInfo, operation: NavigationOperation) =>
      this.pageFade.create(this.getUIContext(), from, to, operation))
    .title($r('app.string.tab_more'), this.rootTitle)
    .titleMode(NavigationTitleMode.Mini)
    .hideBackButton(true)
    .hideToolBar(true)
    .navDestination(this.ToolDestination)
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  private ToolRoot() {
    Stack({ alignContent: Alignment.Top }) {
      Scroll() {
        Column({ space: 14 }) {
          ForEach(this.groups, (group: MoreGroup) => {
            Column({ space: 8 }) {
              Text(group.title)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
                .padding({ left: 6 })
              // 工具入口一行一个，自上而下排列。
              Column() {
                ForEach(group.items, (item: MoreItem, index: number) => {
                  if (index > 0) {
                    Divider()
                      .color($r('sys.color.comp_divider'))
                      .strokeWidth(0.5)
                      .margin({ left: 62, right: 14 })
                  }
                  this.EntryRow(item)
                }, (item: MoreItem) => item.route)
              }
              .width('100%')
              .backgroundColor($r('sys.color.comp_background_primary'))
              .borderRadius(16)
              .clip(true)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (group: MoreGroup) => group.key)
        }
        .padding({ left: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12,
          right: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12, top: ROOT_TITLE_HEIGHT + this.scrollInsets.top + 8,
          bottom: this.dockClearance + this.scrollInsets.bottom })
        .width('100%').constraintSize({ maxWidth: 840 })
        .alignItems(HorizontalAlign.Start)
      }
      .width(LayoutPolicy.matchParent).height(LayoutPolicy.matchParent)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      // Scroll 内容不足一屏时默认垂直居中，这里必须顶部对齐。
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .clipContent(ContentClipMode.BOUNDARY)
      .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureScroll(area); })
    }
    .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureSafe(area); })
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  private ToolDestination(name: string) {
    if (name === 'diagnostics') {
      DiagnosticsPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'logs') {
      LogsPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'requests') {
      RequestsPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'resources') {
      ResourcesPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'settings') {
      SettingsPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'backup') {
      BackupPage({ pageOpacity: this.pageFade.opacityFor(name) })
    } else if (name === 'about') {
      AboutPage({ pageOpacity: this.pageFade.opacityFor(name) })
    }
  }

  @Builder
  private EntryRow(item: MoreItem) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph(item.icon)
          .fontSize(18)
          .fontColor([$r('app.color.brand')])
      }
      .width(36)
      .height(36)
      .borderRadius(10)
      .backgroundColor('#14477EFF')

      Column({ space: 2 }) {
        Text(item.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text(item.desc)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('sys.color.font_tertiary')])
    }
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .accessibilityText(item.title)
    .accessibilityDescription(item.desc)
    .onClick(() => {
      this.pathStack.pushPathByName(item.route, null);
    })
  }
}
