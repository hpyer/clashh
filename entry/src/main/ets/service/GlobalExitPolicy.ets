// GlobalExitPolicy：首次进入全局模式时的出口决策（纯函数，可在 Node 单测）。
// 手动选择只认 profile.proxySelected 中的 GLOBAL；自动继承只注入本次重载的
// selected-map，不改写成用户的手动选择。

export const GLOBAL_GROUP: string = 'GLOBAL';

export type GlobalExitSource = 'manual' | 'inherited' | 'unavailable' | 'saved-unavailable';

export interface GlobalExitDecision {
  source: GlobalExitSource;
  /** manual 时为原选择；inherited 时为应下发给内核的节点或组名；其余为空串。 */
  name: string;
}

interface RuntimeProxyLike {
  name?: string;
  now?: string;
  all?: Object;
  type?: string;
}

/** mihomo 内置策略不是用户订阅的代理节点，不能作为自动继承的出口。 */
const BUILTIN_EXIT_NAMES: string[] = [
  'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'PASS-RULE', 'COMPATIBLE'
];

/** 兼容 { proxies, mode } 与裸代理表两种 getProxies() 快照；畸形输入返回 null。 */
export function parseRuntimeProxySnapshot(raw: string): Record<string, Object> | null {
  try {
    const parsed = JSON.parse(raw) as Record<string, Object> | null;
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return null;
    const wrapped = parsed['proxies'];
    if (wrapped !== undefined) {
      if (wrapped === null || typeof wrapped !== 'object' || Array.isArray(wrapped)) return null;
      return wrapped as Record<string, Object>;
    }
    return parsed;
  } catch (_) {
    return null;
  }
}

function proxyEntry(proxies: Record<string, Object>, name: string): RuntimeProxyLike | null {
  const value = proxies[name];
  if (value === undefined || value === null || typeof value !== 'object' || Array.isArray(value)) return null;
  return value as RuntimeProxyLike;
}

function memberNames(entry: RuntimeProxyLike | null): string[] {
  if (entry === null || !Array.isArray(entry.all)) return [];
  const names: string[] = [];
  const raw = entry.all as Object[];
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i];
    if (typeof item === 'string') names.push(item);
  }
  return names;
}

function isBuiltinExit(name: string, entry: RuntimeProxyLike): boolean {
  if (BUILTIN_EXIT_NAMES.indexOf(name) >= 0) return true;
  if (name === GLOBAL_GROUP && typeof entry.now === 'string') return true;
  return false;
}

/**
 * 沿 now 选择链解析到真实叶子；缺失、循环、空组和内置策略均返回空串。
 * 注意：使用 proxy-providers 时，供应商节点存在于 group.all 中，但不在 mihomo 的
 * tunnel.Proxies() 顶层映射里；只要 now 属于当前组的 all 成员且非内置策略，即为真实可用节点。
 */
export function resolveExitLeaf(proxies: Record<string, Object>, name: string,
  visited: Set<string> = new Set<string>()): string {
  if (name.length === 0 || visited.has(name)) return '';
  const entry = proxyEntry(proxies, name);
  if (entry === null) return '';
  visited.add(name);
  if (typeof entry.now === 'string') {
    if (entry.now.length === 0) return '';
    const child = proxyEntry(proxies, entry.now);
    if (child === null) {
      if (BUILTIN_EXIT_NAMES.indexOf(entry.now) >= 0 || entry.now === GLOBAL_GROUP) return '';
      return memberNames(entry).indexOf(entry.now) >= 0 ? entry.now : '';
    }
    return resolveExitLeaf(proxies, entry.now, visited);
  }
  if (isBuiltinExit(name, entry)) return '';
  return name;
}

/** GLOBAL 的直接成员才可被选择；其实际选择链还必须通到真实代理节点。 */
export function isUsableGlobalExit(proxies: Record<string, Object>, name: string): boolean {
  if (name.length === 0) return false;
  const global = proxyEntry(proxies, GLOBAL_GROUP);
  if (global === null || memberNames(global).indexOf(name) < 0) return false;
  const entry = proxyEntry(proxies, name);
  if (entry === null || isBuiltinExit(name, entry)) return false;
  return resolveExitLeaf(proxies, name).length > 0;
}

/**
 * 沿 now 链寻找第一个可直接作为 GLOBAL 成员的有效出口：
 * mihomo 不会把 hidden: true 的代理组放进 GLOBAL.all，但它们选中的子组或叶子节点
 * 通常在 GLOBAL.all 中；逐层展开可避免隐藏组导致“没有可用的出口节点”。
 */
export function resolveUsableGlobalCandidate(proxies: Record<string, Object>, name: string): string {
  const visited = new Set<string>();
  let cursor = name;
  while (cursor.length > 0 && !visited.has(cursor)) {
    visited.add(cursor);
    if (isUsableGlobalExit(proxies, cursor)) {
      return cursor;
    }
    const entry = proxyEntry(proxies, cursor);
    if (entry === null || typeof entry.now !== 'string' || entry.now.length === 0) {
      return '';
    }
    cursor = entry.now;
  }
  return '';
}

function groupGlobalCandidate(proxies: Record<string, Object>, group: RuntimeProxyLike): string {
  if (typeof group.now === 'string' && group.now.length > 0) {
    const resolved = resolveUsableGlobalCandidate(proxies, group.now);
    if (resolved.length > 0) return resolved;
  }
  if (typeof group.name === 'string' && isUsableGlobalExit(proxies, group.name)) {
    return group.name;
  }
  return '';
}

/**
 * 推导规则主组的当前出口：
 * 1. 优先选未被其他组引用且能解析到有效 GLOBAL 出口的组（兼容多个顶层分流组并存，避免被“国内直连/广告拦截”截胡）；
 * 2. 若所有未引用组都指向直连/拒绝，则选择被引用最多的 Selector 组（真实订阅里“节点选择”常被多个分流组引用）的有效出口；
 * 3. 仍无匹配时退回首个未引用组或首个组，由调用方按规则判定是否可用。
 */
export function primaryRuleSelection(proxies: Record<string, Object>): string {
  const groups: RuntimeProxyLike[] = [];
  const values = Object.values(proxies);
  for (let i = 0; i < values.length; i++) {
    const raw = values[i];
    if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) continue;
    const entry = raw as RuntimeProxyLike;
    if (typeof entry.name !== 'string' || entry.name === GLOBAL_GROUP || typeof entry.now !== 'string') continue;
    groups.push(entry);
  }
  const refCount: Record<string, number> = {};
  for (let i = 0; i < groups.length; i++) {
    const members = memberNames(groups[i]);
    for (let j = 0; j < members.length; j++) {
      const m = members[j];
      refCount[m] = (refCount[m] ?? 0) + 1;
    }
  }
  let firstUnreferenced: RuntimeProxyLike | null = null;
  for (let i = 0; i < groups.length; i++) {
    const g = groups[i];
    if ((refCount[g.name as string] ?? 0) === 0) {
      if (firstUnreferenced === null) firstUnreferenced = g;
      const candidate = groupGlobalCandidate(proxies, g);
      if (candidate.length > 0) {
        return candidate;
      }
    }
  }
  let bestReferencedSelector: RuntimeProxyLike | null = null;
  let bestRefs = 0;
  let bestCandidate = '';
  for (let i = 0; i < groups.length; i++) {
    const g = groups[i];
    const refs = refCount[g.name as string] ?? 0;
    if (refs > bestRefs && g.type === 'Selector') {
      const candidate = groupGlobalCandidate(proxies, g);
      if (candidate.length > 0) {
        bestReferencedSelector = g;
        bestRefs = refs;
        bestCandidate = candidate;
      }
    }
  }
  if (bestReferencedSelector !== null && bestCandidate.length > 0) {
    return bestCandidate;
  }
  const root = firstUnreferenced ?? (groups.length > 0 ? groups[0] : null);
  return root !== null && typeof root.now === 'string' ? root.now : '';
}

/**
 * 优先保留手动 GLOBAL 选择；未手动选择过时继承规则主组当前有效出口。
 * 手动值已失效时明确返回 saved-unavailable，绝不悄悄改成规则节点或直连。
 */
export function resolveGlobalExit(proxies: Record<string, Object>,
  saved: Record<string, string>): GlobalExitDecision {
  const manual = saved[GLOBAL_GROUP];
  if (typeof manual === 'string' && manual.length > 0) {
    const global = proxyEntry(proxies, GLOBAL_GROUP);
    // 手动 DIRECT/REJECT 也属于用户明确选择，只要仍是 GLOBAL 成员就保留。
    if (global !== null && memberNames(global).indexOf(manual) >= 0) {
      return { source: 'manual', name: manual };
    }
    return { source: 'saved-unavailable', name: '' };
  }
  const inherited = resolveUsableGlobalCandidate(proxies, primaryRuleSelection(proxies));
  if (inherited.length === 0) {
    return { source: 'unavailable', name: '' };
  }
  return { source: 'inherited', name: inherited };
}
