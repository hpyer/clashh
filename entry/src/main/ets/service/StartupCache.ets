// StartupCache：冷启动本地快照缓存（cacheDir）
// 1. 首页代理快照（proxy_snapshot.json）：启动首帧秒开代理组/选中节点，后台静默对齐内核；
// 2. 代理供应商列表与流量配额（provider_cache.json）：跨重启复用供应商列表和配额，
//    TTL 内不再重复发 HTTP 请求，过期或手动刷新时再并发更新。

import { fileIo } from '@kit.CoreFileKit';
import { DelayHistory, Proxy, ProxyGroup } from 'proxy_core';

const PROXY_SNAPSHOT_VERSION: number = 1;
const PROVIDER_CACHE_VERSION: number = 1;
const PROXY_SNAPSHOT_FILE: string = 'proxy_snapshot.json';
const PROVIDER_CACHE_FILE: string = 'provider_cache.json';

/** 供应商流量配额缓存新鲜期：15 分钟内冷启动/切页直接复用，不重复拉取 HTTP。 */
export const PROVIDER_QUOTA_TTL_MS: number = 15 * 60 * 1000;
/** 磁盘最多保留的 profile 供应商缓存数，避免旧配置无限增长。 */
const MAX_CACHED_PROFILES: number = 8;

/** 精简后的代理快照条目（仅保留首页渲染与延迟展示必需字段）。 */
export interface CompactProxyEntry {
  name: string;
  type: string;
  all?: string[];
  now?: string;
  hidden?: boolean;
  history?: DelayHistory[];
}

export interface ProxySnapshotCache {
  v: number;
  profileUid: string;
  savedAt: number;
  mode: string;
  matchTarget: string;
  groupOrder: string[];
  proxies: Record<string, CompactProxyEntry>;
}

export interface HydratedProxySnapshot {
  profileUid: string;
  savedAt: number;
  mode: string;
  matchTarget: string;
  groups: ProxyGroup[];
  proxies: Record<string, Proxy>;
}

export interface CachedProviderItem {
  name: string;
  iconText: string;
  vehicleType: string;
  nodeCount: number;
  updatedAt: number;
  usedBytes: number;
  totalBytes: number;
}

export interface CachedProviderQuota {
  usedBytes: number;
  totalBytes: number;
  fetchedAt: number;
  /** 上次 HEAD 未拿到 subscription-userinfo 而 GET 成功时记为 true，下次跳过无效 HEAD。 */
  preferGet?: boolean;
}

export interface ProfileProviderCacheEntry {
  savedAt: number;
  providers: CachedProviderItem[];
  quotas: Record<string, CachedProviderQuota>;
}

export interface ProviderCacheStore {
  v: number;
  profiles: Record<string, ProfileProviderCacheEntry>;
}

// ===== 纯逻辑：序列化、反序列化与新鲜度判断（可本地单测） =====

export function buildProxySnapshotPayload(
  profileUid: string,
  mode: string,
  matchTarget: string,
  groups: ProxyGroup[],
  proxies: Record<string, Proxy>,
  now: number
): ProxySnapshotCache {
  const compact: Record<string, CompactProxyEntry> = {};
  const keys = Object.keys(proxies);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const p = proxies[k];
    if (p === undefined || p === null) continue;
    const entry: CompactProxyEntry = {
      name: p.name,
      type: p.type
    };
    if (Array.isArray(p.all) && p.all.length > 0) {
      entry.all = p.all.slice();
    }
    if (typeof p.now === 'string' && p.now.length > 0) {
      entry.now = p.now;
    }
    if (p.hidden === true) {
      entry.hidden = true;
    }
    if (Array.isArray(p.history) && p.history.length > 0) {
      const last = p.history[p.history.length - 1];
      if (last !== undefined && last !== null && typeof last.delay === 'number') {
        entry.history = [{ time: last.time, delay: last.delay }];
      }
    }
    compact[k] = entry;
  }
  const groupOrder: string[] = [];
  for (let i = 0; i < groups.length; i++) {
    groupOrder.push(groups[i].name);
  }
  return {
    v: PROXY_SNAPSHOT_VERSION,
    profileUid,
    savedAt: now,
    mode,
    matchTarget,
    groupOrder,
    proxies: compact
  };
}

function hydrateProxyEntry(entry: CompactProxyEntry): Proxy {
  const history: DelayHistory[] = [];
  if (Array.isArray(entry.history)) {
    for (let i = 0; i < entry.history.length; i++) {
      const item = entry.history[i];
      if (item !== undefined && item !== null && typeof item.delay === 'number') {
        history.push({ time: item.time, delay: item.delay });
      }
    }
  }
  const proxy: Proxy = {
    name: entry.name,
    type: entry.type,
    alive: true,
    udp: false,
    uot: false,
    xudp: false,
    tfo: false,
    mptcp: false,
    smux: false,
    interface: '',
    dialerProxy: '',
    routingMark: 0,
    providerName: '',
    history,
    extra: {}
  };
  if (Array.isArray(entry.all)) {
    proxy.all = entry.all.slice();
  }
  if (typeof entry.now === 'string') {
    proxy.now = entry.now;
  }
  if (entry.hidden === true) {
    proxy.hidden = true;
  }
  return proxy;
}

export function parseProxySnapshotPayload(raw: string): HydratedProxySnapshot | null {
  try {
    const parsed = JSON.parse(raw) as ProxySnapshotCache | null;
    if (parsed === null || typeof parsed !== 'object') return null;
    if (parsed.v !== PROXY_SNAPSHOT_VERSION) return null;
    if (typeof parsed.profileUid !== 'string' || parsed.profileUid.length === 0) return null;
    if (parsed.proxies === undefined || parsed.proxies === null || typeof parsed.proxies !== 'object') return null;

    const proxies: Record<string, Proxy> = {};
    const keys = Object.keys(parsed.proxies);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      const item = parsed.proxies[k];
      if (item === undefined || item === null || typeof item.name !== 'string' || typeof item.type !== 'string') {
        continue;
      }
      proxies[k] = hydrateProxyEntry(item);
    }

    const groups: ProxyGroup[] = [];
    const order = Array.isArray(parsed.groupOrder) ? parsed.groupOrder : [];
    for (let i = 0; i < order.length; i++) {
      const name = order[i];
      const proxy = proxies[name];
      if (proxy !== undefined && Array.isArray(proxy.all)) {
        groups.push(proxy as ProxyGroup);
      }
    }
    if (groups.length === 0) return null;

    const mode = typeof parsed.mode === 'string' && parsed.mode.length > 0 ? parsed.mode : 'rule';
    const matchTarget = typeof parsed.matchTarget === 'string' ? parsed.matchTarget : '';
    const savedAt = typeof parsed.savedAt === 'number' && Number.isFinite(parsed.savedAt) ? parsed.savedAt : 0;
    return {
      profileUid: parsed.profileUid,
      savedAt,
      mode,
      matchTarget,
      groups,
      proxies
    };
  } catch (_) {
    return null;
  }
}

export function isProviderQuotaFresh(
  quota: CachedProviderQuota | undefined,
  now: number,
  ttlMs: number = PROVIDER_QUOTA_TTL_MS
): boolean {
  if (quota === undefined || quota.totalBytes <= 0 || quota.fetchedAt <= 0) {
    return false;
  }
  if (now < quota.fetchedAt) {
    return false;
  }
  return now - quota.fetchedAt < ttlMs;
}

export function parseProviderCacheStore(raw: string): ProviderCacheStore {
  const empty: ProviderCacheStore = { v: PROVIDER_CACHE_VERSION, profiles: {} };
  try {
    const parsed = JSON.parse(raw) as ProviderCacheStore | null;
    if (parsed === null || typeof parsed !== 'object' || parsed.v !== PROVIDER_CACHE_VERSION) {
      return empty;
    }
    if (parsed.profiles === undefined || parsed.profiles === null || typeof parsed.profiles !== 'object') {
      return empty;
    }
    const profiles: Record<string, ProfileProviderCacheEntry> = {};
    const uids = Object.keys(parsed.profiles);
    for (let i = 0; i < uids.length; i++) {
      const uid = uids[i];
      const entry = parsed.profiles[uid];
      if (entry === undefined || entry === null || typeof entry !== 'object') continue;
      const providers: CachedProviderItem[] = [];
      if (Array.isArray(entry.providers)) {
        for (let j = 0; j < entry.providers.length; j++) {
          const item = entry.providers[j];
          if (item === undefined || item === null || typeof item.name !== 'string' || item.name.length === 0) continue;
          providers.push({
            name: item.name,
            iconText: typeof item.iconText === 'string' ? item.iconText : 'P',
            vehicleType: typeof item.vehicleType === 'string' ? item.vehicleType : 'Proxy',
            nodeCount: typeof item.nodeCount === 'number' ? item.nodeCount : 0,
            updatedAt: typeof item.updatedAt === 'number' ? item.updatedAt : 0,
            usedBytes: typeof item.usedBytes === 'number' ? item.usedBytes : 0,
            totalBytes: typeof item.totalBytes === 'number' ? item.totalBytes : 0
          });
        }
      }
      const quotas: Record<string, CachedProviderQuota> = {};
      if (entry.quotas !== undefined && entry.quotas !== null && typeof entry.quotas === 'object') {
        const qKeys = Object.keys(entry.quotas);
        for (let j = 0; j < qKeys.length; j++) {
          const qk = qKeys[j];
          const q = entry.quotas[qk];
          if (q === undefined || q === null || typeof q.totalBytes !== 'number' || q.totalBytes <= 0) continue;
          quotas[qk] = {
            usedBytes: typeof q.usedBytes === 'number' ? Math.max(0, q.usedBytes) : 0,
            totalBytes: q.totalBytes,
            fetchedAt: typeof q.fetchedAt === 'number' ? q.fetchedAt : 0,
            preferGet: q.preferGet === true
          };
        }
      }
      profiles[uid] = {
        savedAt: typeof entry.savedAt === 'number' ? entry.savedAt : 0,
        providers,
        quotas
      };
    }
    return { v: PROVIDER_CACHE_VERSION, profiles };
  } catch (_) {
    return empty;
  }
}

export function pruneProviderCacheStore(store: ProviderCacheStore): ProviderCacheStore {
  const uids = Object.keys(store.profiles);
  if (uids.length <= MAX_CACHED_PROFILES) {
    return store;
  }
  uids.sort((a: string, b: string) => (store.profiles[b]?.savedAt ?? 0) - (store.profiles[a]?.savedAt ?? 0));
  const kept: Record<string, ProfileProviderCacheEntry> = {};
  for (let i = 0; i < MAX_CACHED_PROFILES; i++) {
    kept[uids[i]] = store.profiles[uids[i]];
  }
  return { v: PROVIDER_CACHE_VERSION, profiles: kept };
}

// ===== 磁盘 IO（原子写入，全部吞错，绝不影响主流程） =====

async function writeFileAtomic(path: string, content: string): Promise<void> {
  const tmpPath = path + '.tmp';
  const file = await fileIo.open(tmpPath,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    await fileIo.write(file.fd, content);
  } finally {
    await fileIo.close(file);
  }
  await fileIo.rename(tmpPath, path);
}

export async function readProxySnapshotCache(cacheDir: string): Promise<HydratedProxySnapshot | null> {
  if (cacheDir.length === 0) return null;
  try {
    const raw = await fileIo.readText(`${cacheDir}/${PROXY_SNAPSHOT_FILE}`);
    return parseProxySnapshotPayload(raw);
  } catch (_) {
    return null;
  }
}

export async function writeProxySnapshotCache(
  cacheDir: string,
  profileUid: string,
  mode: string,
  matchTarget: string,
  groups: ProxyGroup[],
  proxies: Record<string, Proxy>
): Promise<void> {
  if (cacheDir.length === 0 || profileUid.length === 0 || groups.length === 0) return;
  try {
    const payload = buildProxySnapshotPayload(profileUid, mode, matchTarget, groups, proxies, Date.now());
    await writeFileAtomic(`${cacheDir}/${PROXY_SNAPSHOT_FILE}`, JSON.stringify(payload));
  } catch (_) {
    // 缓存写入失败不影响主流程。
  }
}

export async function clearProxySnapshotCache(cacheDir: string): Promise<void> {
  if (cacheDir.length === 0) return;
  try {
    await fileIo.unlink(`${cacheDir}/${PROXY_SNAPSHOT_FILE}`);
  } catch (_) {
    // 文件不存在时忽略。
  }
}

export async function readProviderCacheStore(cacheDir: string): Promise<ProviderCacheStore> {
  if (cacheDir.length === 0) return { v: PROVIDER_CACHE_VERSION, profiles: {} };
  try {
    const raw = await fileIo.readText(`${cacheDir}/${PROVIDER_CACHE_FILE}`);
    return parseProviderCacheStore(raw);
  } catch (_) {
    return { v: PROVIDER_CACHE_VERSION, profiles: {} };
  }
}

export async function writeProviderCacheStore(cacheDir: string, store: ProviderCacheStore): Promise<void> {
  if (cacheDir.length === 0) return;
  try {
    const pruned = pruneProviderCacheStore(store);
    await writeFileAtomic(`${cacheDir}/${PROVIDER_CACHE_FILE}`, JSON.stringify(pruned));
  } catch (_) {
    // 缓存写入失败不影响主流程。
  }
}
