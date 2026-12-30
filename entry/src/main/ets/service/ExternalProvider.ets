// ExternalProvider：外部代理供应商（proxy-providers）的纯解析与格式化逻辑
// 与 UI 解耦，便于宿主端 Node.js 自动化回归测试。

export interface ProviderSubscriptionInfo {
  upload: number;
  download: number;
  total: number;
  expire: number;
}

export interface ProxyProviderInfo {
  name: string;
  type: string;
  vehicleType: string;
  nodeCount: number;
  updatedAt: number;
  subscriptionInfo: ProviderSubscriptionInfo | null;
}

interface RawSubscriptionInfo {
  upload?: number;
  download?: number;
  total?: number;
  expire?: number;
  Upload?: number;
  Download?: number;
  Total?: number;
  Expire?: number;
}

interface RawExternalProvider {
  name?: string;
  type?: string;
  vehicleType?: string;
  proxies?: Object[];
  updatedAt?: string | number;
  subscriptionInfo?: RawSubscriptionInfo | null;
}

function nonNegativeNumber(value: number | undefined): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return 0;
  return value;
}

function parseUpdatedAt(value: string | number | undefined): number {
  if (typeof value === 'number') {
    if (!Number.isFinite(value) || value <= 0) return 0;
    return value < 1e12 ? value * 1000 : value;
  }
  if (typeof value === 'string') {
    const trimmed = value.trim();
    if (trimmed.length === 0) return 0;
    const ms = Date.parse(trimmed);
    return Number.isFinite(ms) && ms > 0 ? ms : 0;
  }
  return 0;
}

function parseSubscriptionInfo(raw: RawSubscriptionInfo | null | undefined): ProviderSubscriptionInfo | null {
  if (raw === null || raw === undefined || typeof raw !== 'object') return null;
  const upload = nonNegativeNumber(raw.upload ?? raw.Upload);
  const download = nonNegativeNumber(raw.download ?? raw.Download);
  const total = nonNegativeNumber(raw.total ?? raw.Total);
  const expire = nonNegativeNumber(raw.expire ?? raw.Expire);
  if (upload === 0 && download === 0 && total === 0 && expire === 0) return null;
  return { upload, download, total, expire };
}

/**
 * 解析内核 QueryProviders 返回的 JSON 数组：
 * - 过滤内置 Compatible 虚拟供应商（如 default）与无名项；
 * - 兼容大小写 subscriptionInfo 字段与时间戳/ISO 时间字符串；
 * - 按名称稳定排序；遇到非法 JSON 返回空数组。
 */
export function parseExternalProviders(raw: string): ProxyProviderInfo[] {
  if (typeof raw !== 'string' || raw.trim().length === 0) return [];
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (_) {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  const items: ProxyProviderInfo[] = [];
  for (let i = 0; i < parsed.length; i++) {
    const entry = parsed[i] as RawExternalProvider | null;
    if (entry === null || entry === undefined || typeof entry !== 'object') continue;
    const name = typeof entry.name === 'string' ? entry.name.trim() : '';
    const vehicleType = typeof entry.vehicleType === 'string' ? entry.vehicleType.trim() : '';
    if (name.length === 0 || vehicleType === 'Compatible') continue;
    const type = typeof entry.type === 'string' && entry.type.trim().length > 0 ? entry.type.trim() : 'proxy';
    const nodeCount = Array.isArray(entry.proxies) ? entry.proxies.length : 0;
    items.push({
      name: name,
      type: type,
      vehicleType: vehicleType,
      nodeCount: nodeCount,
      updatedAt: parseUpdatedAt(entry.updatedAt),
      subscriptionInfo: parseSubscriptionInfo(entry.subscriptionInfo)
    });
  }
  items.sort((a: ProxyProviderInfo, b: ProxyProviderInfo): number => a.name.localeCompare(b.name));
  return items;
}

/** 仅 HTTP 类型的远程供应商支持手动触发更新。 */
export function isProviderUpdatable(item: ProxyProviderInfo): boolean {
  return item.vehicleType === 'HTTP';
}

export function formatProviderBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value = bytes;
  let idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  return idx === 0 ? `${Math.round(value)} B` : `${value.toFixed(value >= 100 ? 0 : 1)} ${units[idx]}`;
}

export function formatProviderUpdatedAt(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const date = new Date(ms);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  return `${date.getFullYear()}-${month}-${day} ${hour}:${minute}`;
}

export function formatProviderExpireDate(expireSec: number): string {
  if (!Number.isFinite(expireSec) || expireSec <= 0) return '';
  const ms = expireSec < 1e12 ? expireSec * 1000 : expireSec;
  const date = new Date(ms);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  return `${date.getFullYear()}-${month}-${day}`;
}

export function providerRowKey(item: ProxyProviderInfo): string {
  const sub = item.subscriptionInfo;
  return JSON.stringify([
    item.name,
    item.vehicleType,
    item.nodeCount,
    item.updatedAt,
    sub?.upload ?? 0,
    sub?.download ?? 0,
    sub?.total ?? 0,
    sub?.expire ?? 0
  ]);
}

export type ProviderRpcRequester = (method: number, params?: (string | number | boolean)[], timeoutMs?: number) => Promise<string>;

export async function queryExternalProviders(request: ProviderRpcRequester, connected: boolean,
  method: number): Promise<ProxyProviderInfo[]> {
  if (!connected) return [];
  try {
    return parseExternalProviders(await request(method, [], 5000));
  } catch (_) {
    return [];
  }
}

export interface ProviderUpdateResult {
  applied: boolean;
  ok: boolean;
  errorMessage: string;
}

/**
 * 校验并执行一次供应商更新，确保在配置切换、断连或组件卸载后，晚到的成功/失败响应
 * 均不会触发刷新或提示回调。
 */
export async function runGuardedProviderUpdate(
  request: ProviderRpcRequester,
  method: number,
  providerName: string,
  isStillValid: () => boolean,
  onUpdated: () => Promise<void>
): Promise<ProviderUpdateResult> {
  if (!isStillValid()) {
    return { applied: false, ok: false, errorMessage: '' };
  }
  try {
    await request(method, [providerName], 30000);
    if (!isStillValid()) {
      return { applied: false, ok: false, errorMessage: '' };
    }
    await onUpdated();
    if (!isStillValid()) {
      return { applied: false, ok: false, errorMessage: '' };
    }
    return { applied: true, ok: true, errorMessage: '' };
  } catch (e) {
    if (!isStillValid()) {
      return { applied: false, ok: false, errorMessage: '' };
    }
    const message = e instanceof Error ? e.message : String(e);
    return { applied: true, ok: false, errorMessage: message };
  }
}
