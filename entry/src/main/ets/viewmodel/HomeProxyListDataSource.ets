import { Proxy, ProxyGroup } from 'proxy_core';
import { GroupRoute } from './MainProxyPlan';
import { DelayDisplay } from './ProxyViewModel';

/** Plain snapshots keep off-screen nodes out of ArkUI's component tree. */
export interface HomeProxyListRow {
  id: string;
  revision: number;
  kind: string;
  group: string;
  name: string;
  icon: string;
  current: string;
  route?: GroupRoute;
  selected: boolean;
  expanded: boolean;
  testing: boolean;
  delayState: string;
  delay: number;
  first: boolean;
  last: boolean;
}

function row(kind: string, group: string = '', name: string = ''): HomeProxyListRow {
  return {
    id: JSON.stringify([kind, group, name]), revision: 0, kind, group, name,
    icon: '', current: '', selected: false, expanded: false, testing: false,
    delayState: 'unknown', delay: -1, first: false, last: false
  };
}

function sameRow(a: HomeProxyListRow, b: HomeProxyListRow): boolean {
  return a.route?.exit === b.route?.exit && a.route?.main === b.route?.main &&
    a.route?.pinned === b.route?.pinned && a.route?.canPin === b.route?.canPin &&
    a.route?.follows === b.route?.follows && a.route?.followers === b.route?.followers &&
    a.route?.dynamic === b.route?.dynamic && a.icon === b.icon && a.current === b.current && a.selected === b.selected &&
    a.expanded === b.expanded && a.testing === b.testing && a.delayState === b.delayState &&
    a.delay === b.delay && a.first === b.first && a.last === b.last;
}

/** One LazyForEach feeds the entire home List, including its dashboard header. */
export class HomeProxyListDataSource implements IDataSource {
  private rows: HomeProxyListRow[] = [row('overview'), row('mode'), row('intro')];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.rows.length; }
  getData(index: number): HomeProxyListRow { return this.rows[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener);
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }

  update(groups: ProxyGroup[], proxies: Record<string, Proxy>, expanded: Set<string>, testingGroups: Set<string> | string,
    delayOf: (name: string, groupName?: string) => DelayDisplay, routes?: Map<string, GroupRoute>,
    includeGroupDelay: boolean = false): void {
    const next: HomeProxyListRow[] = [row('overview'), row('mode'), row('intro')];
    const delayCache: Map<string, DelayDisplay> = new Map();
    for (let g = 0; g < groups.length; g++) {
      const group = groups[g];
      const open = expanded.has(group.name);
      const header = row('group', group.name);
      header.name = group.name;
      header.route = routes?.get(group.name);
      header.icon = group.icon ?? '📁';
      header.current = group.now ?? '--';
      header.expanded = open;
      header.testing = typeof testingGroups === 'string'
        ? testingGroups === group.name
        : testingGroups.has(group.name);
      if (includeGroupDelay) {
        const target = header.route?.exit || group.now || '';
        if (target.length > 0 && target !== '--' && target !== 'DIRECT' && target !== 'REJECT' &&
          target !== 'REJECT-DROP' && target !== 'PASS') {
          const cacheKey = delayOf.length >= 2 ? group.name + '\0' + target : target;
          let display = delayCache.get(cacheKey);
          if (display === undefined) {
            display = delayOf(target, group.name);
            delayCache.set(cacheKey, display);
          }
          header.delayState = display.state;
          header.delay = display.value;
        }
      }
      header.first = g === 0;
      header.last = g === groups.length - 1 && (!open || group.all.length === 0);
      next.push(header);
      if (!open) continue;
      for (let n = 0; n < group.all.length; n++) {
        const name = group.all[n];
        // 若成员是子代理组，按其解析后的最终出口节点同步延迟，保证与子组内节点一致。
        const childRoute = routes?.get(name);
        const delayTarget = (childRoute !== undefined && childRoute.exit.length > 0) ? childRoute.exit : name;
        let display: DelayDisplay;
        if (delayTarget === 'DIRECT' || delayTarget === 'REJECT' ||
          delayTarget === 'REJECT-DROP' || delayTarget === 'PASS') {
          display = { state: 'unknown', value: -1 };
        } else {
          const cacheKey = delayOf.length >= 2 ? group.name + '\0' + delayTarget : delayTarget;
          const cached = delayCache.get(cacheKey);
          if (cached !== undefined) {
            display = cached;
          } else {
            display = delayOf(delayTarget, group.name);
            delayCache.set(cacheKey, display);
          }
        }
        const node = row('node', group.name, name);
        node.icon = proxies[name]?.type ?? '';
        node.selected = group.now === name;
        node.testing = display.state === 'testing';
        node.delayState = display.state;
        node.delay = display.value;
        node.last = g === groups.length - 1 && n === group.all.length - 1;
        next.push(node);
      }
    }
    // Membership changes reload only the visible window. History/latency changes
    // notify individual rows, retaining all other keys and scroll position.
    const previous = this.rows;
    const byId: Map<string, HomeProxyListRow> = new Map();
    for (const item of previous) byId.set(item.id, item);
    let structureChanged = previous.length !== next.length;
    const changed: number[] = [];
    for (let i = 0; i < next.length; i++) {
      const old = byId.get(next[i].id);
      if (old !== undefined && sameRow(old, next[i])) {
        next[i] = old;
      } else if (old !== undefined) {
        next[i].revision = old.revision + 1;
        changed.push(i);
      }
      if (previous[i]?.id !== next[i].id) structureChanged = true;
    }
    this.rows = next;
    for (const listener of this.listeners) {
      if (structureChanged) listener.onDataReloaded();
      else for (const index of changed) listener.onDataChange(index);
    }
  }
}
