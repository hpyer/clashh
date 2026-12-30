// CardNodeView：桌面卡片节点视图的纯解析逻辑（不碰文件、网络与系统能力）。
//
// 在线时由内核 /proxies 解析；未连接 VPN 时内核预览进程不一定在跑，
// 卡片提供方直接读当前配置的 YAML 做同样的分组解析，避免「有配置但不显示节点」。

import { parseYaml } from '../utils/YamlParser';

export interface CardNode {
  name: string;
  /** 毫秒；-1 表示超时 / 未测速 */
  delay: number;
  current: boolean;
}

export interface NodeView {
  current: string;
  nodes: CardNode[];
  total: number;
}

interface DelayHistory {
  time: number | string;
  delay: number;
}

export interface ProxyStatus {
  name: string;
  now?: string;
  all?: string[];
  type: string;
  history?: DelayHistory[];
}

interface ProxiesResponse {
  proxies?: Record<string, ProxyStatus>;
  mode?: string;
  ambiguousProxyNames?: string[];
}

interface ConfigEntry {
  name?: string;
  type?: string;
  proxies?: Object;
  use?: Object;
}

/** mihomo 内置策略，配置 YAML 里不会作为 proxies 条目出现。 */
const BUILTIN_TYPES: Record<string, string> = {
  'DIRECT': 'Direct',
  'REJECT': 'Reject',
  'REJECT-DROP': 'Reject',
  'PASS': 'Pass',
  'COMPATIBLE': 'Compatible'
};

/** 有成员或当前选择的条目是代理组，而不是节点。 */
function isGroup(proxy: ProxyStatus | undefined): boolean {
  return proxy !== undefined && (Array.isArray(proxy.all) || proxy.now !== undefined);
}

/** 沿真实选择递归解析；循环、空组或未知名称不当作真实节点。 */
function resolveNode(proxyMap: Record<string, ProxyStatus>, name: string, visited: Set<string>): string {
  if (visited.has(name)) return '';
  visited.add(name);
  const proxy = proxyMap[name];
  if (proxy === undefined) return BUILTIN_TYPES[name] !== undefined ? name : '';
  if (!isGroup(proxy)) return name;
  return proxy.now ? resolveNode(proxyMap, proxy.now, visited) : '';
}

/** 展开所有嵌套成员，去重，且忽略内置策略与未解析的组名。 */
function collectLeafNames(proxyMap: Record<string, ProxyStatus>, names: string[]): string[] {
  const visited: Set<string> = new Set();
  const result: string[] = [];
  const pending: string[] = names.slice().reverse();
  while (pending.length > 0) {
    const name = pending.pop() ?? '';
    if (visited.has(name)) continue;
    visited.add(name);
    const proxy = proxyMap[name];
    if (proxy === undefined) continue;
    if (isGroup(proxy)) {
      const members = proxy.all ?? [];
      for (let i = members.length - 1; i >= 0; i--) pending.push(members[i]);
      if (members.length === 0 && proxy.now) pending.push(proxy.now);
    } else if (BUILTIN_TYPES[name] === undefined) {
      result.push(name);
    }
  }
  return result;
}

function latestDelay(proxy: ProxyStatus | undefined): number {
  const history = proxy?.history;
  if (history === undefined || history.length === 0) return -1;
  const last = history[history.length - 1];
  return last.delay > 0 ? last.delay : -1;
}

/** 当前出口节点优先；卡片只展示真实节点，不把 GLOBAL/自动选择/故障转移当作节点。 */
function parseProxyMap(proxyMap: Record<string, ProxyStatus>, limit: number, mode: string = 'rule',
  ambiguousNames: string[] = []): NodeView {
  const groups = Object.values(proxyMap).filter((proxy: ProxyStatus) =>
    proxy.name !== 'GLOBAL' && isGroup(proxy));
  const referenced: Set<string> = new Set();
  groups.forEach((proxy: ProxyStatus) => {
    proxy.all?.forEach((name: string) => referenced.add(name));
  });
  const root = mode === 'global' ? proxyMap['GLOBAL'] :
    (groups.find((proxy: ProxyStatus) => !referenced.has(proxy.name)) ?? groups[0] ?? proxyMap['GLOBAL']);
  const current = mode === 'direct' ? 'DIRECT' :
    (root?.now ? resolveNode(proxyMap, root.now, new Set<string>()) : '');
  const members = collectLeafNames(proxyMap, root?.all !== undefined && root.all.length > 0
    ? root.all : Object.keys(proxyMap));
  const ordered: string[] = [];
  if (current.length > 0 && proxyMap[current] !== undefined &&
    !isGroup(proxyMap[current]) && BUILTIN_TYPES[current] === undefined) {
    ordered.push(current);
  }
  members.forEach((name: string) => {
    if (!ordered.includes(name)) ordered.push(name);
  });
  const nodes: CardNode[] = ordered.slice(0, limit).map((name: string): CardNode => ({
    name, delay: ambiguousNames.includes(name) ? -1 : latestDelay(proxyMap[name]), current: name === current
  }));
  return { current: current.length > 0 ? current : '--', nodes, total: ordered.length };
}

/** 解析内核 /proxies 响应，尊重真实运行模式。 */
export function parseNodeView(raw: string, limit: number): NodeView {
  const response = JSON.parse(raw) as ProxiesResponse;
  const proxyMap = response.proxies ?? response as Record<string, ProxyStatus>;
  return parseProxyMap(proxyMap, limit, response.mode ?? 'rule', response.ambiguousProxyNames ?? []);
}

function stringList(value: Object | undefined): string[] {
  if (!Array.isArray(value)) {
    return [];
  }
  return (value as Object[])
    .filter((item: Object) => typeof item === 'string')
    .map((item: Object) => item as string);
}

function buildConfigProxyMap(root: Record<string, Object | undefined>,
  selected: Record<string, string>): Record<string, ProxyStatus> {
  const proxyMap: Record<string, ProxyStatus> = {};

  const leafNames: string[] = [];
  const proxiesRaw = root['proxies'];
  if (Array.isArray(proxiesRaw)) {
    (proxiesRaw as Object[]).forEach((item: Object) => {
      if (item === null || typeof item !== 'object') {
        return;
      }
      const entry = item as ConfigEntry;
      if (typeof entry.name !== 'string' || entry.name.length === 0) {
        return;
      }
      if (leafNames.indexOf(entry.name) < 0) {
        leafNames.push(entry.name);
      }
      proxyMap[entry.name] = {
        name: entry.name,
        type: typeof entry.type === 'string' ? entry.type : '',
        history: []
      };
    });
  }

  const groups: ConfigEntry[] = [];
  const groupsRaw = root['proxy-groups'];
  if (Array.isArray(groupsRaw)) {
    (groupsRaw as Object[]).forEach((item: Object) => {
      if (item === null || typeof item !== 'object') {
        return;
      }
      const entry = item as ConfigEntry;
      if (typeof entry.name === 'string' && entry.name.length > 0) {
        groups.push(entry);
      }
    });
  }

  groups.forEach((entry: ConfigEntry) => {
    const name = entry.name as string;
    let members = stringList(entry.proxies);
    // 只挂了 proxy-providers 的组：节点列表要等内核拉取，离线先用配置里的 proxies 近似。
    if (members.length === 0 && stringList(entry.use).length > 0) {
      members = leafNames.slice();
    }
    const picked = selected[name];
    const now = picked !== undefined && picked.length > 0 &&
      (members.length === 0 || members.indexOf(picked) >= 0)
      ? picked
      : (members.length > 0 ? members[0] : '');
    members.forEach((member: string) => {
      if (proxyMap[member] === undefined && BUILTIN_TYPES[member] !== undefined) {
        proxyMap[member] = { name: member, type: BUILTIN_TYPES[member], history: [] };
      }
    });
    proxyMap[name] = {
      name: name,
      type: typeof entry.type === 'string' ? entry.type : '',
      now: now,
      all: members,
      history: []
    };
  });

  return proxyMap;
}

/**
 * 从当前配置 YAML 解析节点视图（未连接时使用，延迟未知为 -1）。
 * 与在线解析共用同一套「根组 → 当前出口 → 成员」规则；selected 为本地保存的节点选择。
 */
export function parseConfigNodeView(content: string, selected: Record<string, string>,
  limit: number): NodeView {
  const root = parseYaml(content);
  return parseProxyMap(buildConfigProxyMap(root, selected), limit);
}
