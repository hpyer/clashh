import { PageFade } from '../common/PageTransition';
import { showClashToast, showClashDialog } from '../common/ClashPopup';
// ConfigurationPage：配置页
// 功能：订阅列表、扫码/链接/文件导入、新建、启用/更新/删除

import { immersiveDestinationTitle, immersiveRootTitle, observeDestinationVisibility, ROOT_TITLE_HEIGHT } from '../common/ImmersiveDestinationTitle';
import { ClashClient, ClashClientState, I18n, Profile, ProfileType, RpcMethod } from 'proxy_core';
import { SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { detectBarcode, scanBarcode, scanCore } from '@kit.ScanKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { parseYaml } from '../utils/YamlParser';
import { ProfileRepository, ProfileStoreData, ProfilePresentationData } from '../service/ProfileRepository';
import { VpnControlService, VpnStopResult } from '../service/VpnControlService';
import { inspectSubscriptionUrl, isHttpSubscription, normalizeProfileInput, shouldRestoreCurrentProfile } from '../service/ProfileInput';
import { isShareLinkPayload, ShareLinkConvertError } from '../service/ShareLinkParser';
import { isProfileRestoreInProgress } from '../service/BackupRestoreGate';
import { canAutomaticallyCheck, subscriptionRowKey, sortProfilesForPresentation } from '../service/SubscriptionPresentation';
import { ensureCoreProfile } from '../service/CoreSession';
import { refreshAllCards } from '../service/CardStateStore';
import { tryAcquireProfileLease, releaseProfileLease } from '../service/ProfileOperationLease';
import { EdgeToEdgeScroll, ScrollInsets } from '../common/EdgeToEdgeScroll';
import { isWidePhoneBreakpoint } from '../common/breakpoint/BreakPointSystem2D';
import { SessionTrafficState, TrafficSessionService } from '../service/TrafficSessionService';
import { MonthlyProfileTraffic } from '../service/MonthlyTrafficRecorder';
import {
  CachedProviderItem,
  CachedProviderQuota,
  ProviderCacheStore,
  PROVIDER_QUOTA_TTL_MS,
  isProviderQuotaFresh,
  readProviderCacheStore,
  writeProviderCacheStore
} from '../service/StartupCache';


interface RawProviderSubscriptionInfo {
  Upload?: number;
  Download?: number;
  Total?: number;
  upload?: number;
  download?: number;
  total?: number;
}

interface RawProviderPayload {
  name?: string;
  proxies?: Object[];
  type?: string;
  vehicleType?: string;
  updatedAt?: string | number;
  subscriptionInfo?: RawProviderSubscriptionInfo;
}

interface ProviderYamlMeta {
  filePath: string;
  prefix: string;
  url: string;
}

interface PendingProviderQuotaTask {
  cacheKey: string;
  name: string;
  url: string;
}

type ProxyProviderItem = CachedProviderItem;

// 编辑、更新与置顶采用 API 26 原生交互材质；删除保留明确红色，不以半透明冲淡风险。
function profileSwipeMaterial(danger: boolean): SystemUiMaterial | undefined {
  if (danger) return undefined;
  if (deviceInfo.apiAvailable('26.0.0')) {
    try {
      if (uiMaterial.isImmersiveMaterialSupported()) {
        return new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
          interactive: true, lightEffect: {} });
      }
    } catch (_) { /* 无材质能力时保留原生按钮，不叠加模拟光感。 */ }
  }
  return undefined;
}

@Component
export struct ConfigurationPage {
  private configurationTitle: NavigationTitleOptions = immersiveRootTitle();
  private readonly fileImportIcon: SymbolGlyphModifier =
    new SymbolGlyphModifier($r('sys.symbol.doc_text_badge_arrow_up'));
  private readonly qrImportIcon: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.qrcode'));
  private readonly saveIcon: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.checkmark'));
  private destinationTitle: NavigationTitleOptions = immersiveDestinationTitle();
  @StorageLink('currentWidthBreakpoint') widthBp: number = 1;
  @Prop @Watch('onActiveChanged') active: boolean = false;
  @State private scrollInsets: ScrollInsets = { top: 0, bottom: 0 };
  private readonly edgeToEdge = new EdgeToEdgeScroll((insets: ScrollInsets): void => { this.scrollInsets = insets; });
  @Prop dockClearance: number = 0;
  private readonly profileScroller: ListScroller = new ListScroller();
  @State private pinChanging: boolean = false;
  private swipeBusy: boolean = false;
  private client: ClashClient = ClashClient.getInstance();
  @State private pageFade: PageFade = new PageFade();
  private pathStack: NavPathStack = new NavPathStack();
  onDestinationVisibilityChanged: (visible: boolean) => void = () => {};
  @StorageLink('ClashH.profileChangeEpoch') @Watch('onProfileChanged') profileChangeEpoch: number = 0;
  @StorageLink('ClashH.appForeground') @Watch('onForegroundChanged') appForeground: boolean = true;
  @State automaticChanging: boolean = false;
  @State rescueUids: string[] = [];
  @State cleanupUids: string[] = [];
  @State cleaningUid: string = '';
  @State recoveringUid: string = '';
  private refreshEpoch: number = 0;
  private pageAlive: boolean = false;
  private scanning: boolean = false;
  @State profiles: Profile[] = [];
  @State providers: ProxyProviderItem[] = [];
  @State private refreshingProviders: boolean = false;
  @State private updatingProviderName: string = '';
  private providerUpdateEpoch: number = 0;
  private readonly providerQuotaCache: Map<string, CachedProviderQuota> = new Map();
  private providerCacheLoaded: boolean = false;
  private providerCacheStore: ProviderCacheStore = { v: 1, profiles: {} };
  private providerCacheProfileUid: string = '';
  private yamlMetaCacheUid: string = '';
  private yamlMetaCacheMtime: number = -1;
  private yamlMetaCache: Map<string, ProviderYamlMeta> = new Map();
  @State currentUid: string = '';
  @State private switchingUid: string = '';
  @State urlInput: string = '';
  @State loading: boolean = false;
  @State editingUid: string = '';
  @State editingName: string = '';
  @State editingUrl: string = '';
  @State editingDesc: string = '';
  @State savingMetadata: boolean = false;
  @State loadError: string = '';
  private repository: ProfileRepository | null = null;
  private readonly trafficService: TrafficSessionService = TrafficSessionService.getInstance();
  @State private traffic: SessionTrafficState = this.trafficService.currentState();
  private readonly receiveTraffic: (value: SessionTrafficState) => void = (value: SessionTrafficState): void => {
    this.traffic = value;
  };

  aboutToAppear(): void {
    this.pageAlive = true;
    observeDestinationVisibility(this.pathStack, this.onDestinationVisibilityChanged);
    if (this.active && this.appForeground) {
      this.startTrafficUpdates();
    }
    this.refresh();
  }

  aboutToDisappear(): void {
    this.pageAlive = false;
    ++this.refreshEpoch;
    ++this.providerUpdateEpoch;
    this.updatingProviderName = '';
    this.refreshingProviders = false;
    this.stopTrafficUpdates();
  }

  private startTrafficUpdates(): void {
    this.traffic = this.trafficService.currentState();
    this.trafficService.subscribe(this.receiveTraffic);
  }

  private stopTrafficUpdates(): void {
    this.trafficService.unsubscribe(this.receiveTraffic);
  }

  onActiveChanged(): void {
    ++this.refreshEpoch;
    ++this.providerUpdateEpoch;
    this.updatingProviderName = '';
    this.refreshingProviders = false;
    if (this.active && this.appForeground) {
      this.startTrafficUpdates();
      void this.refresh();
    } else {
      this.stopTrafficUpdates();
    }
  }

  onForegroundChanged(): void {
    ++this.refreshEpoch;
    ++this.providerUpdateEpoch;
    this.updatingProviderName = '';
    this.refreshingProviders = false;
    if (this.pageAlive && this.active && this.appForeground) {
      this.startTrafficUpdates();
      void this.refresh();
    } else {
      this.stopTrafficUpdates();
    }
  }

  onProfileChanged(): void {
    if (this.pageAlive && this.active && this.appForeground) void this.refresh();
  }

  async refresh(forceProviderQuota: boolean = false): Promise<void> {
    const epoch = ++this.refreshEpoch;
    try {
      const repository = this.getRepository();
      const presentation: ProfilePresentationData = await repository.listForPresentation();
      const data: ProfileStoreData = presentation.store;
      if (!this.pageAlive || epoch !== this.refreshEpoch) return;
      this.profiles = data.profiles;
      this.rescueUids = presentation.rescueUids;
      this.cleanupUids = presentation.cleanupUids;
      if (this.currentUid !== data.current) {
        ++this.providerUpdateEpoch;
        this.updatingProviderName = '';
        this.refreshingProviders = false;
      }
      this.currentUid = data.current;
      this.loadError = '';
      // 索引损坏后从备份/配置文件恢复时提示一次，避免用户以为配置被清空。
      const warning = repository.takeIndexWarning();
      if (warning.length > 0) {
        this.toast(warning);
      }
      if (data.current.length > 0) {
        void this.loadProviders(epoch, data.current, forceProviderQuota);
      } else {
        this.providers = [];
        this.providerCacheProfileUid = '';
      }
    } catch (e) {
      if (!this.pageAlive || epoch !== this.refreshEpoch) return;
      // 只记录错误类型，不记录订阅地址等私密端点。
      console.error('[ConfigurationPage] 读取配置失败: ' + (e as Error).message);
      this.loadError = (e as Error).message;
    }
  }

  // 当前选中的订阅与置顶独立：右滑只改排序，不启用配置。
  sortedProfiles(): Profile[] {
    return sortProfilesForPresentation(this.profiles, this.currentUid);
  }

  private parseUpdatedAt(value: string | number | undefined): number {
    if (typeof value === 'number' && Number.isFinite(value) && value > 0) {
      return value < 1e12 ? value * 1000 : value;
    }
    if (typeof value === 'string' && value.trim().length > 0) {
      const parsed = Date.parse(value);
      return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
    }
    return 0;
  }

  private providerIconText(name: string, prefix: string): string {
    const cleaned = prefix.trim();
    if (cleaned.length > 0) return cleaned;
    const chars = Array.from(name.trim());
    return chars.length > 0 ? chars[0] : 'P';
  }

  private async ensureProviderCacheLoaded(context: common.UIAbilityContext): Promise<void> {
    if (this.providerCacheLoaded) return;
    this.providerCacheLoaded = true;
    const store = await readProviderCacheStore(context.cacheDir);
    this.providerCacheStore = store;
    const uids = Object.keys(store.profiles);
    for (let i = 0; i < uids.length; i++) {
      const uid = uids[i];
      const entry = store.profiles[uid];
      if (entry === undefined) continue;
      const qNames = Object.keys(entry.quotas);
      for (let j = 0; j < qNames.length; j++) {
        const name = qNames[j];
        const key = uid + ':' + name;
        if (!this.providerQuotaCache.has(key)) {
          this.providerQuotaCache.set(key, entry.quotas[name]);
        }
      }
    }
  }

  private persistProviderCache(context: common.UIAbilityContext, currentUid: string, items: ProxyProviderItem[]): void {
    if (currentUid.length === 0) return;
    const quotas: Record<string, CachedProviderQuota> = {};
    const prefix = currentUid + ':';
    this.providerQuotaCache.forEach((val: CachedProviderQuota, key: string) => {
      if (key.startsWith(prefix)) {
        quotas[key.substring(prefix.length)] = val;
      }
    });
    this.providerCacheStore.profiles[currentUid] = {
      savedAt: Date.now(),
      providers: items.slice(),
      quotas
    };
    void writeProviderCacheStore(context.cacheDir, this.providerCacheStore);
  }

  private async readProviderYamlMeta(profileUid: string): Promise<Map<string, ProviderYamlMeta>> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const yamlPath = `${context.filesDir}/profiles/${profileUid}.yaml`;
    const mtime = await this.statProviderMtime(yamlPath);
    if (this.yamlMetaCacheUid === profileUid && mtime > 0 && this.yamlMetaCacheMtime === mtime) {
      return this.yamlMetaCache;
    }
    const metas = new Map<string, ProviderYamlMeta>();
    try {
      const yamlText = await fileIo.readText(yamlPath);
      const parsed: Record<string, Object | undefined> = parseYaml(yamlText);
      const rawProviders = parsed['proxy-providers'] as Record<string, Object | undefined> | undefined;
      if (rawProviders !== undefined && rawProviders !== null && typeof rawProviders === 'object') {
        const keys = Object.keys(rawProviders);
        for (let i = 0; i < keys.length; i++) {
          const entry = rawProviders[keys[i]] as Record<string, Object | undefined> | undefined;
          if (entry === undefined || entry === null || typeof entry !== 'object') continue;
          const relPath = typeof entry['path'] === 'string' ? (entry['path'] as string).trim() : '';
          let filePath = '';
          if (relPath.length > 0) {
            const normalized = relPath.startsWith('./') ? relPath.substring(2) : relPath;
            filePath = normalized.startsWith('/') ? normalized : `${context.filesDir}/${normalized}`;
          }
          const override = entry['override'] as Record<string, Object | undefined> | undefined;
          let rawPrefix = '';
          if (override !== undefined && override !== null && typeof override === 'object' &&
            typeof override['additional-prefix'] === 'string') {
            rawPrefix = override['additional-prefix'] as string;
          } else if (typeof entry['additional-prefix'] === 'string') {
            rawPrefix = entry['additional-prefix'] as string;
          } else if (typeof entry['prefix'] === 'string') {
            rawPrefix = entry['prefix'] as string;
          }
          const url = typeof entry['url'] === 'string' ? (entry['url'] as string).trim() : '';
          metas.set(keys[i], { filePath, prefix: rawPrefix.trim(), url });
        }
      }
      this.yamlMetaCacheUid = profileUid;
      this.yamlMetaCacheMtime = mtime;
      this.yamlMetaCache = metas;
    } catch (_) {
      // 无法解析配置元数据时回退默认值。
    }
    return metas;
  }

  private parseSubscriptionUserInfoHeader(headerVal: string): CachedProviderQuota | null {
    const uploadMatch = headerVal.match(/upload=(\d+)/i);
    const downloadMatch = headerVal.match(/download=(\d+)/i);
    const totalMatch = headerVal.match(/total=(\d+)/i);
    const total = totalMatch !== null ? Number(totalMatch[1]) : 0;
    if (!Number.isFinite(total) || total <= 0) return null;
    const upload = uploadMatch !== null ? Number(uploadMatch[1]) : 0;
    const download = downloadMatch !== null ? Number(downloadMatch[1]) : 0;
    const used = Math.max(0, (Number.isFinite(upload) ? upload : 0) + (Number.isFinite(download) ? download : 0));
    return { usedBytes: used, totalBytes: total, fetchedAt: Date.now() };
  }

  private extractHeaderUserInfo(headerObj: Object | undefined): string {
    if (headerObj === undefined || headerObj === null || typeof headerObj !== 'object') return '';
    const map = headerObj as Record<string, Object | undefined>;
    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() === 'subscription-userinfo') {
        const val = map[keys[i]];
        if (typeof val === 'string') return val;
      }
    }
    return '';
  }

  private async fetchProviderQuota(
    cacheKey: string,
    url: string,
    forceRefresh: boolean = false
  ): Promise<CachedProviderQuota | null> {
    const existing = this.providerQuotaCache.get(cacheKey);
    if (!forceRefresh && isProviderQuotaFresh(existing, Date.now(), PROVIDER_QUOTA_TTL_MS)) {
      return existing ?? null;
    }
    if (!url.toLowerCase().startsWith('https://')) return null;
    const preferGet = existing?.preferGet === true;
    const methods: http.RequestMethod[] = preferGet
      ? [http.RequestMethod.GET]
      : [http.RequestMethod.HEAD, http.RequestMethod.GET];
    for (let i = 0; i < methods.length; i++) {
      const req = http.createHttp();
      try {
        const res = await req.request(url, {
          method: methods[i],
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 4000,
          readTimeout: 5000,
          header: { 'User-Agent': 'clash-verge/v1.7.7' }
        });
        const rawHeader = this.extractHeaderUserInfo(res.header);
        if (rawHeader.length > 0) {
          const parsed = this.parseSubscriptionUserInfoHeader(rawHeader);
          if (parsed !== null) {
            const nextPreferGet = preferGet || (methods[i] === http.RequestMethod.GET && methods.length > 1);
            const saved: CachedProviderQuota = {
              usedBytes: parsed.usedBytes,
              totalBytes: parsed.totalBytes,
              fetchedAt: parsed.fetchedAt,
              preferGet: nextPreferGet
            };
            this.providerQuotaCache.set(cacheKey, saved);
            return saved;
          }
        }
        if (res.responseCode >= 200 && res.responseCode < 300 && methods[i] === http.RequestMethod.GET) {
          break;
        }
      } catch (_) {
        // 单次请求失败时继续尝试或静默放弃。
      } finally {
        req.destroy();
      }
    }
    return null;
  }

  /** 手动刷新单个外部 HTTP 代理供应商（调用内核 UpdateProvider 并防过期回调串扰）。 */
  private async updateExternalProvider(provider: ProxyProviderItem): Promise<void> {
    if (provider.vehicleType !== 'HTTP' || this.refreshingProviders ||
      this.updatingProviderName.length > 0 || !this.pageAlive || !this.active) {
      return;
    }
    if (this.client.getState() !== ClashClientState.Connected) {
      this.toast(I18n.t('config_provider_core_unavailable'));
      return;
    }
    const updateEpoch = ++this.providerUpdateEpoch;
    const profileUid = this.currentUid;
    this.updatingProviderName = provider.name;
    try {
      await this.client.request(RpcMethod.UpdateProvider, [provider.name], 20000);
      if (!this.pageAlive || !this.active || !this.appForeground ||
        updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
        return;
      }
      this.toast(I18n.t('config_provider_updated', provider.name));
      if (profileUid.length > 0) {
        void this.loadProviders(this.refreshEpoch, profileUid, true);
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      void refreshAllCards(context, false);
    } catch (e) {
      if (!this.pageAlive || !this.active || !this.appForeground ||
        updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
        return;
      }
      this.toast(I18n.t('config_provider_update_failed', (e as Error).message));
    } finally {
      if (updateEpoch === this.providerUpdateEpoch && this.updatingProviderName === provider.name) {
        this.updatingProviderName = '';
      }
    }
  }

  /** 统一刷新全部代理供应商：内核已连接时更新所有 HTTP 供应商并重查列表，未连接时刷新配额或提示内核未就绪。 */
  private async refreshAllProviders(): Promise<void> {
    if (this.refreshingProviders || this.updatingProviderName.length > 0 ||
      this.currentUid.length === 0 || !this.pageAlive || !this.active) {
      return;
    }
    const updateEpoch = ++this.providerUpdateEpoch;
    const profileUid = this.currentUid;
    this.refreshingProviders = true;
    try {
      if (this.client.getState() !== ClashClientState.Connected) {
        const refreshedQuota = await this.loadProviders(this.refreshEpoch, profileUid, true, false);
        if (!this.pageAlive || !this.active || !this.appForeground ||
          updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
          return;
        }
        if (refreshedQuota) {
          this.toast(I18n.t('config_providers_updated'));
        } else {
          this.toast(I18n.t('config_provider_core_unavailable'));
        }
        return;
      }

      const httpProviders = this.providers.filter((item: ProxyProviderItem) => item.vehicleType === 'HTTP');
      let succeeded = 0;
      let failed = 0;
      let lastError = '';
      for (let i = 0; i < httpProviders.length; i++) {
        if (!this.pageAlive || !this.active || !this.appForeground ||
          updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
          return;
        }
        try {
          await this.client.request(RpcMethod.UpdateProvider, [httpProviders[i].name], 20000);
          succeeded++;
        } catch (e) {
          failed++;
          lastError = (e as Error).message;
        }
      }
      if (!this.pageAlive || !this.active || !this.appForeground ||
        updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
        return;
      }
      await this.loadProviders(this.refreshEpoch, profileUid, true, false);
      if (!this.pageAlive || !this.active || !this.appForeground ||
        updateEpoch !== this.providerUpdateEpoch || profileUid !== this.currentUid) {
        return;
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      void refreshAllCards(context, false);
      if (httpProviders.length === 0 || failed === 0) {
        this.toast(I18n.t('config_providers_updated'));
      } else if (succeeded > 0) {
        this.toast(I18n.t('config_providers_update_partial', succeeded, failed));
      } else {
        this.toast(I18n.t('config_provider_update_failed', lastError));
      }
    } finally {
      if (updateEpoch === this.providerUpdateEpoch) {
        this.refreshingProviders = false;
      }
    }
  }

  private async statProviderMtime(filePath: string): Promise<number> {
    try {
      const stat = await fileIo.stat(filePath);
      if (typeof stat.mtime === 'number' && stat.mtime > 0) {
        return stat.mtime < 1e12 ? stat.mtime * 1000 : stat.mtime;
      }
    } catch (_) {
      // 缓存文件可能尚未落盘或位于其他路径。
    }
    return 0;
  }

  private async runQuotaRefreshTasks(
    epoch: number,
    context: common.UIAbilityContext,
    currentUid: string,
    tasks: PendingProviderQuotaTask[],
    forceQuotaRefresh: boolean,
    manageRefreshState: boolean = true
  ): Promise<boolean> {
    if (tasks.length === 0) return false;
    if (manageRefreshState) this.refreshingProviders = true;
    const concurrency = Math.min(4, tasks.length);
    let cursor = 0;
    let updatedAny = false;
    const worker = async (): Promise<void> => {
      while (cursor < tasks.length) {
        const index = cursor++;
        const task = tasks[index];
        const quota = await this.fetchProviderQuota(task.cacheKey, task.url, forceQuotaRefresh);
        if (!this.pageAlive || epoch !== this.refreshEpoch) return;
        if (quota !== null) {
          updatedAny = true;
          this.providers = this.providers.map((item: ProxyProviderItem): ProxyProviderItem => {
            if (item.name !== task.name) return item;
            return {
              name: item.name,
              iconText: item.iconText,
              vehicleType: item.vehicleType,
              nodeCount: item.nodeCount,
              updatedAt: item.updatedAt,
              usedBytes: quota.usedBytes,
              totalBytes: quota.totalBytes
            };
          });
        }
      }
    };
    try {
      const workers: Promise<void>[] = [];
      for (let i = 0; i < concurrency; i++) {
        workers.push(worker());
      }
      await Promise.all(workers);
      if (updatedAny && this.pageAlive && epoch === this.refreshEpoch) {
        this.persistProviderCache(context, currentUid, this.providers);
      }
      return updatedAny;
    } finally {
      if (manageRefreshState && this.pageAlive && epoch === this.refreshEpoch) {
        this.refreshingProviders = false;
      }
    }
  }

  private async loadProviders(epoch: number, currentUid: string, forceQuotaRefresh: boolean = false,
    manageRefreshState: boolean = true): Promise<boolean> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    await this.ensureProviderCacheLoaded(context);
    if (!this.pageAlive || epoch !== this.refreshEpoch) return false;

    // 1. 先从本地磁盘缓存秒开供应商列表与流量，避免重启后空屏或等待内核/网络。
    if (this.providers.length === 0 || this.providerCacheProfileUid !== currentUid) {
      const cachedProfile = this.providerCacheStore.profiles[currentUid];
      this.providers = cachedProfile !== undefined ? cachedProfile.providers.slice() : [];
      this.providerCacheProfileUid = currentUid;
    }

    // 内核尚未连接时保留缓存列表；仅在用户主动刷新配额时直接走 HTTP 补齐流量。
    if (this.client.getState() !== ClashClientState.Connected) {
      if (forceQuotaRefresh && this.providers.length > 0) {
        const metaMap = await this.readProviderYamlMeta(currentUid);
        if (!this.pageAlive || epoch !== this.refreshEpoch) return false;
        const tasks: PendingProviderQuotaTask[] = [];
        for (let i = 0; i < this.providers.length; i++) {
          const meta = metaMap.get(this.providers[i].name);
          if (meta !== undefined && meta.url.length > 0) {
            tasks.push({ cacheKey: currentUid + ':' + this.providers[i].name, name: this.providers[i].name, url: meta.url });
          }
        }
        return await this.runQuotaRefreshTasks(epoch, context, currentUid, tasks, true, manageRefreshState);
      }
      return false;
    }

    try {
      const raw = await this.client.request(RpcMethod.QueryProviders, [], 5000);
      if (!this.pageAlive || epoch !== this.refreshEpoch) return false;
      const parsed: Object | null = JSON.parse(raw) as Object | null;
      const items: ProxyProviderItem[] = [];
      const pushIfExternal = (entry: RawProviderPayload): void => {
        const name = typeof entry.name === 'string' ? entry.name.trim() : '';
        const vehicle = typeof entry.vehicleType === 'string' ? entry.vehicleType : '';
        const pType = typeof entry.type === 'string' ? entry.type.toLowerCase() : 'proxy';
        if (name.length === 0 || name === 'default' || vehicle === 'Compatible' || pType === 'rule') {
          return;
        }
        const count = Array.isArray(entry.proxies) ? entry.proxies.length : 0;
        const updatedAt = this.parseUpdatedAt(entry.updatedAt);
        let usedBytes = 0;
        let totalBytes = 0;
        const info = entry.subscriptionInfo;
        if (info !== undefined && info !== null) {
          const up = typeof info.Upload === 'number' ? info.Upload : (typeof info.upload === 'number' ? info.upload : 0);
          const down = typeof info.Download === 'number' ? info.Download : (typeof info.download === 'number' ? info.download : 0);
          const total = typeof info.Total === 'number' ? info.Total : (typeof info.total === 'number' ? info.total : 0);
          if (total > 0) {
            usedBytes = Math.max(0, up + down);
            totalBytes = total;
          }
        }
        items.push({
          name,
          iconText: this.providerIconText(name, ''),
          vehicleType: vehicle || 'Proxy',
          nodeCount: count,
          updatedAt,
          usedBytes,
          totalBytes
        });
      };
      if (Array.isArray(parsed)) {
        const arr = parsed as RawProviderPayload[];
        for (let i = 0; i < arr.length; i++) {
          if (arr[i] !== null && typeof arr[i] === 'object') pushIfExternal(arr[i]);
        }
      } else if (parsed !== null && typeof parsed === 'object') {
        const map = parsed as Record<string, RawProviderPayload>;
        const keys = Object.keys(map);
        for (let i = 0; i < keys.length; i++) {
          const val = map[keys[i]];
          if (val !== null && typeof val === 'object') pushIfExternal(val);
        }
      }
      const now = Date.now();
      const pendingQuotaTasks: PendingProviderQuotaTask[] = [];
      if (items.length > 0 && currentUid.length > 0) {
        const metaMap = await this.readProviderYamlMeta(currentUid);
        for (let i = 0; i < items.length; i++) {
          const meta = metaMap.get(items[i].name);
          const cacheKey = currentUid + ':' + items[i].name;
          if (items[i].totalBytes > 0) {
            // 内核已返回配额，同步刷新本地缓存时间戳。
            const prev = this.providerQuotaCache.get(cacheKey);
            this.providerQuotaCache.set(cacheKey, {
              usedBytes: items[i].usedBytes,
              totalBytes: items[i].totalBytes,
              fetchedAt: now,
              preferGet: prev?.preferGet === true
            });
          }
          if (meta !== undefined) {
            items[i].iconText = this.providerIconText(items[i].name, meta.prefix);
            if (items[i].updatedAt === 0 && meta.filePath.length > 0) {
              items[i].updatedAt = await this.statProviderMtime(meta.filePath);
            }
            if (items[i].totalBytes === 0 && meta.url.length > 0) {
              const cached = this.providerQuotaCache.get(cacheKey);
              if (cached !== undefined && cached.totalBytes > 0) {
                items[i].usedBytes = cached.usedBytes;
                items[i].totalBytes = cached.totalBytes;
              }
              if (forceQuotaRefresh || !isProviderQuotaFresh(cached, now, PROVIDER_QUOTA_TTL_MS)) {
                pendingQuotaTasks.push({ cacheKey, name: items[i].name, url: meta.url });
              }
            }
          }
          if (items[i].updatedAt === 0) {
            items[i].updatedAt = await this.statProviderMtime(`${context.filesDir}/proxies/${items[i].name}`);
          }
        }
      }
      if (!this.pageAlive || epoch !== this.refreshEpoch) return false;
      items.sort((a: ProxyProviderItem, b: ProxyProviderItem) => a.name.localeCompare(b.name));
      this.providers = items;
      this.providerCacheProfileUid = currentUid;
      this.persistProviderCache(context, currentUid, items);

      // 并发补全缺失或超过 TTL 的 HTTP 供应商流量（不阻塞列表首屏渲染）。
      if (pendingQuotaTasks.length > 0) {
        await this.runQuotaRefreshTasks(epoch, context, currentUid, pendingQuotaTasks, forceQuotaRefresh, manageRefreshState);
      }
      return true;
    } catch (_) {
      // 内核查询失败时保留已展示的缓存列表，不清空成空白。
      return false;
    }
  }

  /** 解析扫描结果：兼容订阅地址与 ss/vmess/vless/trojan/hysteria/tuic/anytls 分享链接 */
  parseScanResult(rawValue: string): string {
    const value = normalizeProfileInput(rawValue);
    return isHttpSubscription(value) || isShareLinkPayload(value) ? value : '';
  }

  /** 先选来源：读取相册二维码时不启动相机，也不在相机预览上叠加图库。 */
  async scanQR(): Promise<void> {
    if (this.scanning || this.loading || !this.active || !this.pageAlive) return;
    this.scanning = true;
    const previousInput = this.urlInput;
    try {
      const raw = await this.readQRCode();
      if (raw === null) return;
      if (!this.pageAlive || !this.active || this.urlInput !== previousInput) return;
      const url = this.parseScanResult(raw);
      if (url) {
        this.urlInput = url;
        this.toast(I18n.t('config_scan_recognized'));
      } else {
        this.toast(I18n.t('config_scan_invalid'));
      }
    } finally {
      this.scanning = false;
    }
  }

  private async readQRCode(): Promise<string | null> {
    if (!canIUse('SystemCapability.Multimedia.Scan.Core')) {
      this.toast(I18n.t('config_scan_unsupported'));
      return null;
    }
    try {
      if (canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
        let camera = true;
        if (deviceInfo.apiAvailable('26.0.0')) {
          camera = scanCore.isDefaultScanSupported();
        }
        const album = canIUse('SystemCapability.FileManagement.PhotoAccessHelper.Core');
        if (!camera && !album) {
          this.toast(I18n.t('config_scan_unsupported'));
          return null;
        }
        let fromAlbum = !camera;
        if (camera && album) {
          const choice = await showClashDialog(this.getUIContext(), {
            title: I18n.t('config_scan_qr'),
            buttons: [
              { text: I18n.t('config_scan_album'), color: $r('app.color.brand') },
              { text: I18n.t('config_scan_camera'), color: $r('app.color.brand') },
              { text: I18n.t('common_cancel'), color: $r('sys.color.font_secondary') }
            ]
          }).catch(() => null);
          if (!choice || (choice.index !== 0 && choice.index !== 1) || !this.pageAlive || !this.active) return null;
          fromAlbum = choice.index === 0;
        }

        if (fromAlbum) {
          const options = new photoAccessHelper.PhotoSelectOptions();
          options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
          options.maxSelectNumber = 1;
          options.isPhotoTakingSupported = false;
          options.isPreviewForSingleSelectionSupported = false;
          options.globalMovingPhotoState = photoAccessHelper.MovingPhotoBadgeStateType.MOVING_PHOTO_DISABLED;
          const selection = await new photoAccessHelper.PhotoViewPicker().select(options);
          if (!this.pageAlive || !this.active || !selection.photoUris.length) return null;
          // 仅将用户选中的 URI 交给 Scan Kit，不读取图片字节、不保存路径。
          const codes = await detectBarcode.decode({ uri: selection.photoUris[0] },
            { scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false });
          return codes.length === 1 ? codes[0].originalValue : '';
        } else {
          const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
          const result = await scanBarcode.startScanForResult(ctx, {
            scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: true, enableAlbum: false
          });
          return result.originalValue;
        }
      }
      this.toast(I18n.t('config_scan_unsupported'));
    } catch (e) {
      const code = (e as BusinessError).code;
      if (this.pageAlive && this.active && code !== scanCore.ScanErrorCode.SCAN_SERVICE_CANCELED) {
        this.toast(I18n.t('config_scan_failed', String(code ?? 'unknown')));
      }
    }
    return null;
  }

  /** 从链接导入：HTTPS 走订阅下载，节点分享链接在本地转成 Clash 配置 */
  async importFromUrl(): Promise<void> {
    if (this.loading) return;
    const value = normalizeProfileInput(this.urlInput);
    if (!value) {
      this.toast(I18n.t('config_enter_link'));
      return;
    }
    const subscription = isHttpSubscription(value);
    if (!subscription && !isShareLinkPayload(value)) {
      this.toast(I18n.t('config_unrecognized_link'));
      return;
    }
    let allowInsecureHttp = false;
    if (subscription) {
      const urlInfo = inspectSubscriptionUrl(value);
      if (!urlInfo.valid) {
        if (!urlInfo.secure && urlInfo.host.length > 0) {
          // http 只在用户明确确认风险后才放行，不做静默降级。
          const riskConfirmed = await this.confirm(I18n.t('config_http_risk_import'));
          if (!riskConfirmed) {
            this.toast(I18n.t('config_import_cancelled'));
            return;
          }
          allowInsecureHttp = true;
        } else {
          this.toast(urlInfo.reason);
          return;
        }
      }
    }
    this.loading = true;
    try {
      const repository = this.getRepository();
      const profile = subscription
        ? await repository.importFromUrl(value, allowInsecureHttp)
        : await repository.importFromShareLinks(value);
      // 发布已落盘的配置变化，让首页立即丢弃旧配置的连接错误。
      this.profileChangeEpoch += 1;
      await this.activateProfile(profile.uid, I18n.t('config_import_enabled', profile.name));
      this.urlInput = '';
    } catch (e) {
      this.showImportFailure(e as Error);
    } finally {
      this.loading = false;
      await this.refresh();
    }
  }

  async importFromFile(): Promise<void> {
    try {
      const documentPicker = new picker.DocumentViewPicker();
      const result = await documentPicker.select({ maxSelectNumber: 1 });
      if (result.length > 0) {
        const profile = await this.getRepository().importFromFile(result[0]);
        this.profileChangeEpoch += 1;
        await this.activateProfile(profile.uid, I18n.t('config_import_enabled', profile.name));
        await this.refresh();
      }
    } catch (e) {
      this.showImportFailure(e as Error);
    }
  }

  async useProfile(uid: string): Promise<void> {
    if (uid === this.currentUid || this.switchingUid === uid) return; // 重复点击当前或切换中的卡片不重载内核。
    if (this.recoveringUid.length > 0 || this.hasRescue(uid)) {
      this.toast(I18n.t('subscription_rescue_hint')); return;
    }
    await this.activateProfile(uid, I18n.t('config_enabled'));
  }

  /**
   * 启用/切换配置：必须等内核 Load 成功后才把 current 持久化。
   * 失败时把索引 current 复原为原配置并尽力让内核重新加载原配置；
   * 新导入的配置本体已经保存，不会因为启用失败而丢失。
   */
  private async activateProfile(uid: string, successMessage: string): Promise<void> {
    if (isProfileRestoreInProgress()) { this.toast(I18n.t('backup_requires_offline')); return; }
    const repository = this.getRepository();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const lease = tryAcquireProfileLease();
    if (lease === 0) { this.toast(I18n.t('subscription_operation_busy')); return; }
    let previousUid = '';
    let loadAttempted = false;
    this.switchingUid = uid;
    try {
      // 租约覆盖读取实际当前配置、内核加载、提交选择及失败回滚。
      const presentation = await repository.listForPresentation();
      previousUid = presentation.store.current;
      if (!presentation.store.profiles.some((item: Profile) => item.uid === uid)) {
        throw new Error(I18n.t('profile_repo_not_found'));
      }
      if (presentation.rescueUids.includes(uid)) throw new Error(I18n.t('subscription_rescue_required'));
      loadAttempted = true;
      this.client = await ensureCoreProfile(context, uid, true, false, lease);
      await repository.setCurrent(uid, lease);
      this.profileChangeEpoch += 1;
      this.currentUid = uid;
      this.toast(successMessage);
    } catch (e) {
      const message = (e as Error).message;
      const hadPrevious = loadAttempted && shouldRestoreCurrentProfile(previousUid, uid);
      let previousRestored = false;
      if (hadPrevious) {
        try {
          await repository.setCurrent(previousUid, lease);
          this.client = await ensureCoreProfile(context, previousUid, true, false, lease);
          this.currentUid = previousUid;
          previousRestored = true;
        } catch (_) {
          // 保持真实仓库选择，不对未经确认的回滚显示成功。
        }
      }
      this.showActivationFailure(message, previousRestored);
    } finally {
      releaseProfileLease(lease);
      this.switchingUid = '';
      // 只有内核加载、索引提交或回滚都已结束，才从真实仓库刷新两种尺寸的桌面卡片。
      if (loadAttempted) void refreshAllCards(context, false);
      await this.refresh();
    }
  }

  /** 分享链接批量导入失败时，逐条列出每一行的失败原因（对话框可滚动，不丢弃明细）。 */
  private describeImportFailure(error: Error): string {
    if (error instanceof ShareLinkConvertError && error.errors.length > 0) {
      const lines: string[] = [];
      for (let i = 0; i < error.errors.length; i++) {
        const item = error.errors[i];
        const scheme = item.scheme.length > 0 ? item.scheme : I18n.t('config_unknown_scheme');
        const prefix = item.line > 0 ? I18n.t('config_line_prefix', item.line, scheme) : '';
        lines.push(prefix + item.reason);
      }
      return I18n.t('config_import_share_errors', error.errors.length) + lines.join('\n');
    }
    return error.message.length > 0 ? error.message : I18n.t('config_unknown_error');
  }

  /** 导入失败用对话框展示完整原因（含逐条分享链接错误），toast 放不下多行文本。 */
  private showImportFailure(error: Error): void {
    const message = this.describeImportFailure(error);
    console.error('[ConfigurationPage] 导入失败: ' + message);
    try {
      showClashDialog(this.getUIContext(), {
        title: I18n.t('config_import_failed_title'),
        message: message,
        buttons: [{ text: I18n.t('config_got_it'), color: '#E84026' }]
      }).catch(() => {});
    } catch (dialogError) {
      this.toast(I18n.t('config_import_failed_toast', message));
    }
  }

  private showActivationFailure(message: string, hadPrevious: boolean): void {
    const hint = hadPrevious ? I18n.t('config_activation_kept_previous') : I18n.t('config_activation_saved');
    try {
      showClashDialog(this.getUIContext(), {
        title: I18n.t('config_activation_failed_title'),
        message: message + '\n' + hint,
        buttons: [{ text: I18n.t('config_got_it'), color: '#E84026' }]
      }).catch(() => {});
    } catch (dialogError) {
      this.toast(I18n.t('config_activation_failed_toast', message));
    }
  }

  async updateProfile(profile: Profile): Promise<void> {
    if (this.cleaningUid.length > 0 || this.hasCleanup(profile.uid)) {
      this.toast(I18n.t('subscription_cleanup_pending')); return;
    }
    if (this.recoveringUid.length > 0 || this.hasRescue(profile.uid)) {
      this.toast(I18n.t('subscription_rescue_hint')); return;
    }
    let allowInsecureHttp = false;
    const profileUrl = profile.url;
    if (profile.type === ProfileType.Remote && profileUrl !== undefined) {
      const urlInfo = inspectSubscriptionUrl(profileUrl);
      if (!urlInfo.valid) {
        if (!urlInfo.secure && urlInfo.host.length > 0) {
          const riskConfirmed = await this.confirm(I18n.t('config_http_risk_update'));
          if (!riskConfirmed) {
            this.toast(I18n.t('config_update_cancelled'));
            return;
          }
          allowInsecureHttp = true;
        } else {
          this.toast(urlInfo.reason);
          return;
        }
      }
    }
    try {
      await this.getRepository().update(profile, allowInsecureHttp);
    } catch (e) {
      console.error('[ConfigurationPage] 更新订阅失败:', (e as Error).message);
      this.toast(I18n.t('config_update_failed', (e as Error).message));
      await this.refresh();
      return;
    }
    await this.refresh(profile.uid === this.currentUid);
    this.toast(I18n.t(this.hasCleanup(profile.uid) ? 'subscription_cleanup_pending' : 'config_updated'));
  }

  hasRescue(uid: string): boolean {
    return this.rescueUids.includes(uid);
  }

  hasCleanup(uid: string): boolean {
    return this.cleanupUids.includes(uid);
  }

  async cleanupProfile(profile: Profile): Promise<void> {
    if (this.cleaningUid.length > 0 || this.recoveringUid.length > 0) return;
    this.cleaningUid = profile.uid;
    try {
      const confirmed = await this.confirm(I18n.t('subscription_cleanup_confirm'));
      if (!confirmed) return;
      await this.getRepository().cleanupLastGood(profile.uid);
      this.toast(I18n.t('subscription_cleanup_success'));
    } catch (error) {
      this.toast(I18n.t('subscription_cleanup_action_failed', (error as Error).message));
    } finally {
      await this.refresh();
      this.cleaningUid = '';
    }
  }

  async restoreProfile(profile: Profile): Promise<void> {
    if (this.recoveringUid.length > 0) return;
    this.recoveringUid = profile.uid;
    try {
      const confirmed = await this.confirm(I18n.t('subscription_rescue_confirm'));
      if (!confirmed) return;
      await this.getRepository().recoverLastGood(profile.uid);
      this.toast(I18n.t('subscription_rescue_success'));
    } catch (error) {
      this.toast(I18n.t('subscription_rescue_action_failed', (error as Error).message));
    } finally {
      // 以文件系统实际状态重读，绝不因一次异常就隐藏仍保留的救援入口。
      await this.refresh();
      this.recoveringUid = '';
    }
  }

  async toggleAutomatic(profile: Profile): Promise<void> {
    if (this.automaticChanging || this.recoveringUid.length > 0) return;
    if (!canAutomaticallyCheck(profile)) {
      this.toast(I18n.t('subscription_auto_https_only'));
      return;
    }
    this.automaticChanging = true;
    try {
      const repository = this.getRepository();
      const data = await repository.list();
      const current = data.profiles.find((item: Profile) => item.uid === profile.uid);
      if (!current) throw new Error(I18n.t('profile_repo_not_found'));
      if (!canAutomaticallyCheck(current)) throw new Error(I18n.t('subscription_auto_https_only'));
      await repository.setAutomatic(current.uid, current.autoUpdate !== true);
    } catch (error) { this.toast((error as Error).message); }
    finally {
      await this.refresh();
      this.automaticChanging = false;
    }
  }

  subscriptionText(profile: Profile): string {
    const info = profile.extra;
    if (!info) return I18n.t('subscription_quota_unknown');
    const remaining = info.total > 0
      ? (Math.max(0, info.total - info.upload - info.download) / (1024 * 1024 * 1024)).toFixed(2) + ' GiB'
      : I18n.t('common_unknown');
    const expires = info.expire > 0 ? new Date(info.expire * 1000).toLocaleDateString() : I18n.t('common_unknown');
    return I18n.t('subscription_quota', remaining, expires);
  }

  checkText(profile: Profile): string {
    const at = profile.lastCheckAt ? this.formatTimestamp(profile.lastCheckAt) : I18n.t('common_unknown');
    return I18n.t('subscription_last_check', at,
      I18n.t('subscription_result_' + (profile.lastCheckResult ?? 'never').replace('-', '_')));
  }

  async deleteProfile(profile: Profile): Promise<void> {
    if (this.recoveringUid.length > 0 || this.hasRescue(profile.uid)) {
      this.toast(I18n.t('subscription_rescue_hint')); return;
    }
    const confirmed = await this.confirm(I18n.t('config_delete_confirm', profile.name));
    if (!confirmed) return;
    try {
      if (profile.uid === this.currentUid) {
        // 删除当前配置前必须先停止 VPN，否则内核会继续使用已删除的 YAML。
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        let result: VpnStopResult;
        try {
          result = await VpnControlService.stop(context);
        } catch (error) {
          this.toast(I18n.t('config_stop_vpn_failed', (error as Error).message));
          return;
        }
        result.warnings.forEach((warning: string) => this.toast(warning));
        if (!result.confirmed) {
          this.toast(I18n.t('config_vpn_not_confirmed'));
          return;
        }
      }
      await this.getRepository().delete(profile);
      this.profileChangeEpoch += 1;
      await this.refresh();
      this.toast(I18n.t('config_deleted'));
    } catch (error) {
      this.toast(I18n.t('config_delete_failed', (error as Error).message));
    }
  }

  openProfile(profile: Profile): void {
    // 列表项的 p 是渲染时捕获的旧对象，改名后可能仍是旧值；
    // 一律以 this.profiles 里的最新数据为准，避免详情页回填旧名称。
    const latest = this.profiles.find((item: Profile) => item.uid === profile.uid) ?? profile;
    this.editingUid = latest.uid;
    this.editingName = latest.name;
    this.editingUrl = latest.url ?? '';
    this.editingDesc = latest.desc ?? '';
    this.pathStack.pushPathByName('profile-detail', null);
  }

  editingProfile(): Profile | undefined {
    return this.profiles.find((profile: Profile) => profile.uid === this.editingUid);
  }

  async saveProfileMetadata(): Promise<void> {
    if (this.savingMetadata) return;
    let allowInsecureHttp = false;
    const editing = this.editingProfile();
    if (editing !== undefined && editing.type === ProfileType.Remote) {
      const urlInfo = inspectSubscriptionUrl(this.editingUrl);
      if (!urlInfo.valid) {
        if (!urlInfo.secure && urlInfo.host.length > 0) {
          const riskConfirmed = await this.confirm(I18n.t('config_http_risk_import'));
          if (!riskConfirmed) {
            this.toast(I18n.t('config_edit_cancelled'));
            return;
          }
          allowInsecureHttp = true;
        } else {
          this.toast(urlInfo.reason);
          return;
        }
      }
    }
    this.savingMetadata = true;
    try {
      await this.getRepository().updateMetadata(
        this.editingUid, this.editingName, this.editingUrl, this.editingDesc, allowInsecureHttp);
      this.profileChangeEpoch += 1;
      await this.refresh();
      this.toast(I18n.t('config_metadata_saved'));
      this.pathStack.pop();
    } catch (error) {
      this.toast(I18n.t('config_save_failed', (error as Error).message));
    } finally {
      this.savingMetadata = false;
    }
  }

  confirm(message: string): Promise<boolean> {
    return new Promise((resolve) => {
      try {
        showClashDialog(this.getUIContext(), {
          title: message,
          buttons: [
            { text: I18n.t('common_cancel'), color: '#666666' },
            { text: I18n.t('common_confirm'), color: '#E84026' }
          ]
        }).then((res) => resolve(res.index === 1))
          .catch(() => resolve(false));
      } catch (error) {
        resolve(false);
      }
    });
  }

  private getRepository(): ProfileRepository {
    if (!this.repository) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.repository = new ProfileRepository(context);
    }
    return this.repository;
  }

  private toast(message: string): void {
    try {
      showClashToast(this.getUIContext(), message);
    } catch (error) {
      console.warn('[ConfigurationPage] 显示提示失败: ' + (error as Error).message);
    }
  }

  profileDesc(profile: Profile): string {
    const desc: string = profile.desc ?? '';
    const legacy = desc.match(/^分享链接导入 · (\d+) 个节点$/);
    if (legacy !== null && legacy.length > 1) {
      return I18n.t('share_import_desc', Number(legacy[1]));
    }
    return desc || I18n.t('config_detail_updated') + ' ' + this.updatedText(profile);
  }

  profileTypeText(profile: Profile): string {
    return profile.type === ProfileType.Remote ? I18n.t('config_type_remote') : I18n.t('config_type_local');
  }

  private formatTimestamp(ms: number): string {
    const date = new Date(ms);
    const month = String(date.getMonth() + 1).padStart(2, '0');
    const day = String(date.getDate()).padStart(2, '0');
    const hour = String(date.getHours()).padStart(2, '0');
    const minute = String(date.getMinutes()).padStart(2, '0');
    return `${date.getFullYear()}-${month}-${day} ${hour}:${minute}`;
  }

  updatedText(profile: Profile): string {
    if (!profile.updated) return I18n.t('common_unknown');
    return this.formatTimestamp(profile.updated);
  }

  private profileMonthlyBytes(uid: string): number {
    const list: MonthlyProfileTraffic[] = this.traffic.monthlyTraffic;
    for (let i = 0; i < list.length; i++) {
      if (list[i].profileId === uid) {
        return Math.min(Number.MAX_SAFE_INTEGER, Math.max(0, list[i].upload + list[i].download));
      }
    }
    return 0;
  }

  private formatTrafficBytes(bytes: number): string {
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
    Navigation(this.pathStack) {
      this.ProfileRoot()
    }
    .mode(NavigationMode.Stack)
    .customNavContentTransition((from: NavContentInfo, to: NavContentInfo, operation: NavigationOperation) =>
      this.pageFade.create(this.getUIContext(), from, to, operation))
    .title($r('app.string.tab_config'), this.configurationTitle)
    .titleMode(NavigationTitleMode.Mini)
    .hideBackButton(true)
    .hideToolBar(true)
    .menus([
      { value: I18n.t('config_import_file'), symbolIcon: this.fileImportIcon, action: () => { this.importFromFile(); } },
      { value: I18n.t('config_scan_qr'), symbolIcon: this.qrImportIcon, action: () => { this.scanQR(); } }
    ])
    .navDestination(this.ProfileDestination)
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  private ProfileRoot() {
    Stack({ alignContent: Alignment.Top }) {
      List({ space: 10, scroller: this.profileScroller }) {
        ListItem() {
          Column({ space: 8 }) {
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                TextInput({ placeholder: $r('app.string.config_link_placeholder'), text: this.urlInput })
                  .layoutWeight(1).height(42).fontSize(14)
                  .type(InputType.Normal)
                  .enabled(!this.loading)
                  .accessibilityText($r('app.string.config_link_placeholder'))
                  .onChange((v: string) => { this.urlInput = v; })
                Button($r('app.string.config_import'))
                  .height(42).fontSize(14).fontWeight(FontWeight.Medium)
                  .padding({ left: 18, right: 18 })
                  .type(ButtonType.Capsule)
                  .enabled(!this.loading)
                  .onClick(() => this.importFromUrl())
              }
              .width('100%')
              if (this.loading) {
                // 等待远程订阅下载时明确告知用户，不用按钮置灰代替进度反馈。
                Row({ space: 8 }) {
                  LoadingProgress().width(18).height(18)
                  Text(isHttpSubscription(this.urlInput) ? $r('app.string.config_downloading') :
                    $r('app.string.config_importing')).fontSize(12)
                    .fontColor($r('sys.color.font_secondary'))
                }
                .width('100%').justifyContent(FlexAlign.Center).padding({ top: 4, bottom: 2 })
              }
            }
            .padding(12)
            .width('100%')
            .constraintSize({ maxWidth: 720 })
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_primary'))

            if (this.profiles.length > 0) {
              Row({ space: 6 }) {
                Text($r('app.string.config_section_profiles'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_secondary'))
                Text(String(this.profiles.length))
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_tertiary'))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                  .borderRadius(8)
                  .backgroundColor($r('app.color.button_container_background'))
                Blank()
                if (this.traffic.trafficMonth.length > 0) {
                  Text(this.traffic.trafficMonth)
                    .fontSize(11)
                    .fontColor($r('sys.color.font_tertiary'))
                }
              }
              .width('100%')
              .constraintSize({ maxWidth: 720 })
              .padding({ left: 4, right: 4, top: 6 })

              Text($r('app.string.config_swipe_hint'))
                .fontSize(11)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
                .constraintSize({ maxWidth: 720 })
                .padding({ left: 4, right: 4, bottom: 2 })
            }
          }
          .width('100%').alignItems(HorizontalAlign.Center)
          .padding({ top: this.scrollInsets.top + ROOT_TITLE_HEIGHT + 6 })
        }
        if (this.loadError.length > 0 && this.profiles.length === 0) {
          ListItem() {
          Column({ space: 12 }) {
            Text($r('app.string.config_load_failed_title')).fontSize(14).fontColor($r('app.color.error'))
            Text(this.loadError).fontSize(12).fontColor($r('sys.color.font_tertiary'))
            Button($r('app.string.config_retry'))
              .height(36).fontSize(13).type(ButtonType.Capsule)
              .onClick(() => this.refresh())
          }.width('100%').constraintSize({ minHeight: 160 }).justifyContent(FlexAlign.Center)
          }
        } else if (this.profiles.length === 0) {
          ListItem() {
          Column() {
            Text($r('app.string.config_empty')).fontSize(13).fontColor($r('sys.color.font_tertiary'))
          }.width('100%').constraintSize({ minHeight: 160 }).justifyContent(FlexAlign.Center)
          }
        } else {
          ForEach(this.sortedProfiles(), (p: Profile) => {
            ListItem() {
              this.ProfileCard(p)
            }.width('100%').constraintSize({ maxWidth: 720 })
              .swipeAction(this.profileSwipeOptions(p))
          // 包含检查结果、自动检查开关与套餐，避免未变化下载复用陈旧卡片。
          }, (p: Profile) => subscriptionRowKey(p, this.hasRescue(p.uid), this.hasCleanup(p.uid)))
        }
        if (this.providers.length > 0) {
          ListItem() {
            Column({ space: 8 }) {
              Row({ space: 6 }) {
                Text($r('app.string.config_section_providers'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_secondary'))
                Text(String(this.providers.length))
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_tertiary'))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                  .borderRadius(8)
                  .backgroundColor($r('app.color.button_container_background'))
                Blank()
                if (this.refreshingProviders) {
                  LoadingProgress().width(16).height(16).color($r('app.color.brand_text'))
                    .margin({ right: 4 })
                } else {
                  SymbolGlyph($r('sys.symbol.arrow_clockwise'))
                    .fontSize(15)
                    .fontColor([this.updatingProviderName.length === 0 ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary')])
                    .padding({ left: 8, right: 6, top: 6, bottom: 6 })
                    .accessibilityText($r('app.string.config_update'))
                    .onClick(() => {
                      void this.refreshAllProviders();
                    })
                }
              }
              .width('100%')
              .padding({ left: 4, right: 4, top: 8 })
              .alignItems(VerticalAlign.Center)

              Column() {
                ForEach(this.providers, (provider: ProxyProviderItem, index: number) => {
                  if (index > 0) {
                    Divider()
                      .color($r('sys.color.comp_divider'))
                      .strokeWidth(0.5)
                      .margin({ left: 62, right: 14 })
                  }
                  this.ProviderRow(provider)
                }, (provider: ProxyProviderItem) =>
                  provider.name + ':' + provider.iconText + ':' + provider.nodeCount + ':' +
                  provider.vehicleType + ':' + provider.updatedAt + ':' + provider.usedBytes + ':' +
                  provider.totalBytes + ':' +
                  (this.updatingProviderName === provider.name || (this.refreshingProviders && provider.vehicleType === 'HTTP') ? '1' : '0'))
              }
              .width('100%')
              .backgroundColor($r('sys.color.comp_background_primary'))
              .borderRadius(16)
              .clip(true)
            }
            .width('100%')
            .constraintSize({ maxWidth: 720 })
          }.width('100%')
        }
      }
      .width(LayoutPolicy.matchParent).height(LayoutPolicy.matchParent)
      .padding({ left: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12,
        right: isWidePhoneBreakpoint(this.widthBp) ? 16 : 12 })
      .alignListItem(ListItemAlign.Center)
      // 原生列表底部偏移不会像假尾项那样再带入一份 List space: 10。
      .contentEndOffset(this.dockClearance + this.scrollInsets.bottom)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .clipContent(ContentClipMode.BOUNDARY)
      .scrollBar(BarState.Off)
      .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureScroll(area); })
    }
    .width('100%').height('100%').backgroundColor($r('sys.color.background_secondary'))
    .onAreaChange((_: Area, area: Area) => { this.edgeToEdge.measureSafe(area); })
  }

  @Builder
  private ProfileDestination(name: string) {
    if (name === 'profile-detail') {
      NavDestination() {
        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 8 }) {
              Text($r('app.string.config_detail_name'))
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              TextInput({ placeholder: $r('app.string.config_name_placeholder'), text: this.editingName })
                .height(42)
                .fontSize(14)
                .onChange((value: string) => { this.editingName = value; })
            }
            .padding(14)
            .width('100%')
            .backgroundColor($r('sys.color.comp_background_primary'))
            .borderRadius(14)

            if (this.editingProfile()?.type === ProfileType.Remote) {
              Column({ space: 8 }) {
                Text($r('app.string.config_subscription_url'))
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                  .width('100%')
                TextInput({ placeholder: 'https://…', text: this.editingUrl })
                  .height(42)
                  .fontSize(13)
                  .type(InputType.Normal)
                  .onChange((value: string) => { this.editingUrl = value; })
                Text($r('app.string.config_url_hint'))
                  .fontSize(11)
                  .fontColor($r('sys.color.font_tertiary'))
                  .width('100%')
              }
              .padding(14)
              .width('100%')
              .backgroundColor($r('sys.color.comp_background_primary'))
              .borderRadius(14)
            }

            Column({ space: 8 }) {
              Text($r('app.string.config_note'))
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              TextArea({ placeholder: $r('app.string.config_optional'), text: this.editingDesc })
                .height(88)
                .fontSize(13)
                .onChange((value: string) => { this.editingDesc = value; })
            }
            .padding(14)
            .width('100%')
            .backgroundColor($r('sys.color.comp_background_primary'))
            .borderRadius(14)

            Column() {
              this.DetailRow($r('app.string.config_detail_type'), this.editingProfile() ? this.profileTypeText(this.editingProfile() as Profile) : '--')
              Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5).margin({ left: 14, right: 14 })
              this.DetailRow($r('app.string.config_detail_file'), this.editingProfile()?.file ?? '--')
              Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5).margin({ left: 14, right: 14 })
              this.DetailRow($r('app.string.config_detail_updated'), this.editingProfile() ? this.updatedText(this.editingProfile() as Profile) : '--')
            }
            .width('100%')
            .backgroundColor($r('sys.color.comp_background_primary'))
            .borderRadius(16)
            .clip(true)

          }
          .padding({ left: 12, right: 12, top: 12, bottom: 24 })
          .width('100%')
          .constraintSize({ maxWidth: 720 })
        }
        .width('100%')
        .height('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .title($r('app.string.config_detail_title'), this.destinationTitle)
      .opacity(this.pageFade.opacityFor(name))
      .menus([{
        value: this.savingMetadata ? I18n.t('config_saving') : I18n.t('common_save'),
        symbolIcon: this.saveIcon,
        isEnabled: !this.savingMetadata,
        action: () => { this.saveProfileMetadata(); }
      }])
      .hideBackButton(false)
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.background_secondary'))
    }
  }

  @Builder
  private DetailRow(label: ResourceStr, value: string) {
    Row({ space: 12 }) {
      Text(label).fontSize(14).fontColor($r('sys.color.font_primary')).layoutWeight(1)
      Text(value)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .height(48)
    .padding({ left: 14, right: 14 })
    .width('100%')
  }

  // 原生滑动先收回再打开详情/确认或重排，避免销毁仍在回弹的 ListItem。
  private collapseProfileSwipe(): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      let done = false;
      let timer = -1;
      const finish = (): void => {
        if (done) return;
        done = true;
        if (timer >= 0) clearTimeout(timer);
        resolve();
      };
      timer = setTimeout(finish, 500);
      try { this.profileScroller.closeAllSwipeActions({ onFinish: finish }); }
      catch (_) { finish(); }
    });
  }

  async toggleProfilePin(profile: Profile): Promise<void> {
    if (this.pinChanging) return;
    this.pinChanging = true;
    try {
      await this.collapseProfileSwipe();
      const repository = this.getRepository();
      const data = await repository.list();
      const latest = data.profiles.find((item: Profile): boolean => item.uid === profile.uid);
      if (!latest) throw new Error(I18n.t('profile_repo_not_found'));
      await repository.setPinned(latest.uid, (latest.pinnedAt ?? 0) <= 0);
      // 排序偏好不影响连接状态，不发送配置内容变化事件。
      await this.refresh();
    } catch (error) { this.toast((error as Error).message); }
    finally { this.pinChanging = false; }
  }

  private async profileSwipeAction(profile: Profile, action: string): Promise<void> {
    if (this.swipeBusy) return;
    this.swipeBusy = true;
    try {
      await this.collapseProfileSwipe();
      const latest = this.profiles.find((item: Profile): boolean => item.uid === profile.uid);
      if (!latest) return;
      if (action === 'edit') this.openProfile(latest);
      else if (action === 'update') {
        if (latest.type !== ProfileType.Remote) { this.toast(I18n.t('profile_repo_local_no_update')); return; }
        await this.updateProfile(latest);
      } else if (action === 'delete') await this.deleteProfile(latest);
    } finally { this.swipeBusy = false; }
  }

  private profileSwipeOptions(profile: Profile): SwipeActionOptions {
    return {
      edgeEffect: SwipeEdgeEffect.Spring,
      start: { builder: (): void => { this.ProfilePinAction(profile); } },
      end: { builder: (): void => { this.ProfileEditActions(profile); } }
    };
  }

  @Builder
  private ProfileSwipeButton(icon: Resource, label: Resource, danger: boolean, pinAccent: boolean,
    enabled: boolean, action: () => void) {
    Column({ space: 4 }) {
      if (deviceInfo.apiAvailable('26.0.0')) {
        Button() {
          SymbolGlyph(icon).fontSize(19)
            .fontColor([danger ? Color.White : pinAccent ? $r('app.color.brand') : $r('sys.color.font_primary')])
        }
        .width(44).height(44).type(ButtonType.Circle)
        .backgroundColor(danger ? $r('app.color.error') : $r('app.color.button_container_background'))
        .systemMaterial(profileSwipeMaterial(danger))
        .enabled(enabled).onClick(action).accessibilityText(label)
      } else {
        Button() {
          SymbolGlyph(icon).fontSize(19)
            .fontColor([danger ? Color.White : pinAccent ? $r('app.color.brand') : $r('sys.color.font_primary')])
        }
        .width(44).height(44).type(ButtonType.Circle)
        .backgroundColor(danger ? $r('app.color.error') : $r('app.color.button_container_background'))
        .enabled(enabled).onClick(action).accessibilityText(label)
      }
      Text(label).fontSize(10).fontColor($r('sys.color.font_secondary')).maxLines(1)
    }.width(52).justifyContent(FlexAlign.Center).opacity(enabled ? 1 : 0.4)
  }

  @Builder
  private ProfileEditActions(profile: Profile) {
    Row({ space: 8 }) {
      this.ProfileSwipeButton($r('sys.symbol.square_and_pencil'), $r('app.string.config_edit'), false, false,
        !this.savingMetadata, () => { void this.profileSwipeAction(profile, 'edit'); })
      this.ProfileSwipeButton($r('sys.symbol.arrow_clockwise'), $r('app.string.config_update'), false, false,
        profile.type === ProfileType.Remote && !this.hasRescue(profile.uid) && !this.hasCleanup(profile.uid) &&
        this.recoveringUid.length === 0 && this.cleaningUid.length === 0,
        () => { void this.profileSwipeAction(profile, 'update'); })
      this.ProfileSwipeButton($r('sys.symbol.trash'), $r('app.string.config_delete'), true, false,
        !this.hasRescue(profile.uid) && this.recoveringUid.length === 0,
        () => { void this.profileSwipeAction(profile, 'delete'); })
    }.width(188).height('100%').padding({ left: 8, right: 8 }).justifyContent(FlexAlign.Center)
  }

  @Builder
  private ProfilePinAction(profile: Profile) {
    Row() {
      this.ProfileSwipeButton((profile.pinnedAt ?? 0) > 0 ? $r('sys.symbol.pin_slash') : $r('sys.symbol.pin'),
        (profile.pinnedAt ?? 0) > 0 ? $r('app.string.config_unpin') : $r('app.string.config_pin'), false, true,
        !this.pinChanging, () => { void this.toggleProfilePin(profile); })
    }.width(68).height('100%').padding({ left: 8, right: 8 }).justifyContent(FlexAlign.Center)
  }

  @Builder
  private ProviderRow(provider: ProxyProviderItem) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        Text(provider.iconText)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.brand_text'))
          .maxLines(1)
      }
      .width(36)
      .height(36)
      .borderRadius(10)
      .backgroundColor('#14477EFF')
      .margin({ top: 2 })

      Column({ space: 5 }) {
        Row({ space: 6 }) {
          Text(provider.name)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          Text($r('app.string.config_provider_nodes', provider.nodeCount))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(8)
            .backgroundColor($r('app.color.button_container_background'))
            .maxLines(1)
          Blank()
          if (provider.vehicleType === 'HTTP') {
            if (this.updatingProviderName === provider.name || this.refreshingProviders) {
              LoadingProgress().width(15).height(15).color($r('app.color.brand_text'))
                .margin({ right: 2 })
            } else {
              SymbolGlyph($r('sys.symbol.arrow_clockwise'))
                .fontSize(15)
                .fontColor([this.updatingProviderName.length === 0 && !this.refreshingProviders
                  ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary')])
                .padding({ left: 8, right: 2, top: 4, bottom: 4 })
                .accessibilityText($r('app.string.config_update'))
                .onClick(() => {
                  void this.updateExternalProvider(provider);
                })
            }
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(provider.updatedAt > 0
          ? provider.vehicleType + ' · ' + this.formatTimestamp(provider.updatedAt)
          : provider.vehicleType)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (provider.totalBytes > 0) {
          Row({ space: 10 }) {
            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(4)
                .borderRadius(2)
                .backgroundColor($r('app.color.button_container_background'))
              Row()
                .width(Math.max(2, Math.min(100, Math.round(100 * provider.usedBytes / provider.totalBytes))) + '%')
                .height(4)
                .borderRadius(2)
                .backgroundColor(provider.usedBytes / provider.totalBytes > 0.85
                  ? $r('app.color.error') : $r('app.color.brand'))
            }
            .layoutWeight(1)
            .height(4)

            Text(this.formatTrafficBytes(provider.usedBytes) + ' / ' + this.formatTrafficBytes(provider.totalBytes))
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  ProfileCard(p: Profile) {
    Column({ space: 8 }) {
      // 卡片主体负责切换；自动检查、恢复与清理按钮放在兄弟区域，
      // 避免点击功能按钮时同时切换当前配置。
      Row() {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(p.name)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            if ((p.pinnedAt ?? 0) > 0) {
              SymbolGlyph($r('sys.symbol.pin_fill')).fontSize(11).fontColor([$r('app.color.brand')])
                .accessibilityText($r('app.string.config_pinned'))
            }
            if (p.uid === this.switchingUid) {
              Row({ space: 4 }) {
                LoadingProgress().width(10).height(10).color($r('app.color.brand_text'))
                Text($r('app.string.config_switching'))
                  .fontSize(10)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.brand_text'))
              }
              .padding({ left: 6, right: 7, top: 2, bottom: 2 })
              .backgroundColor('#14477EFF')
              .borderRadius(8)
              .alignItems(VerticalAlign.Center)
            } else if (p.uid === this.currentUid) {
              Text($r('app.string.config_current'))
                .fontSize(10)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .backgroundColor($r('app.color.brand'))
                .borderRadius(8)
            }
            Blank()
            if (this.traffic.trafficMonth.length > 0) {
              Text(this.formatTrafficBytes(this.profileMonthlyBytes(p.uid)))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.profileMonthlyBytes(p.uid) > 0 ? $r('app.color.brand_text') : $r('sys.color.font_tertiary'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor(this.profileMonthlyBytes(p.uid) > 0 ? '#12477EFF' : $r('app.color.button_container_background'))
                .maxLines(1)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(this.profileDesc(p))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (p.type === ProfileType.Remote && p.extra !== undefined) {
            Text(this.subscriptionText(p))
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (p.type === ProfileType.Remote && (p.lastCheckAt ?? 0) > 0) {
            Text(this.checkText(p))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .accessibilityDescription(p.uid === this.currentUid ?
        $r('app.string.config_current') : $r('app.string.config_enable'))
      .onClick(() => { void this.useProfile(p.uid); })

      if (p.type === ProfileType.Remote || this.hasCleanup(p.uid) || this.hasRescue(p.uid)) {
        Divider().color($r('sys.color.comp_divider')).strokeWidth(0.5)
        Column({ space: 6 }) {
          if (p.type === ProfileType.Remote) {
            Row({ space: 8 }) {
              Button(!canAutomaticallyCheck(p) ? $r('app.string.subscription_auto_https_only') :
                p.autoUpdate === true ? $r('app.string.subscription_auto_on') : $r('app.string.subscription_auto_off'))
                .buttonStyle(ButtonStyleMode.TEXTUAL)
                .fontSize(12)
                .height(28)
                .padding({ left: 10, right: 10 })
                .borderRadius(14)
                .backgroundColor(p.autoUpdate === true ? '#14477EFF' : $r('app.color.button_container_background'))
                .enabled(!this.automaticChanging && this.recoveringUid.length === 0 && canAutomaticallyCheck(p))
                .accessibilityDescription($r('app.string.subscription_auto_hint'))
                .onClick(() => this.toggleAutomatic(p))
            }
            .width('100%')
          }
          if (this.hasCleanup(p.uid)) {
            Text($r('app.string.subscription_cleanup_pending')).fontSize(11).fontColor($r('app.color.warning'))
            Button(this.cleaningUid === p.uid ? $r('app.string.subscription_cleanup_running') :
              $r('app.string.subscription_cleanup_action'))
              .buttonStyle(ButtonStyleMode.TEXTUAL).fontSize(12)
              .enabled(this.cleaningUid.length === 0 && this.recoveringUid.length === 0)
              .accessibilityDescription($r('app.string.subscription_cleanup_confirm'))
              .onClick(() => { void this.cleanupProfile(p); })
          } else if (this.hasRescue(p.uid)) {
            Text($r('app.string.subscription_rescue_hint')).fontSize(11).fontColor($r('app.color.warning'))
            Button(this.recoveringUid === p.uid ? $r('app.string.subscription_rescue_running') :
              $r('app.string.subscription_rescue_action'))
              .buttonStyle(ButtonStyleMode.TEXTUAL).fontSize(12)
              .enabled(this.recoveringUid.length === 0)
              .accessibilityDescription($r('app.string.subscription_rescue_confirm'))
              .onClick(() => { void this.restoreProfile(p); })
          }
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start).padding(12).width('100%')
    .backgroundColor($r('sys.color.comp_background_primary')).borderRadius(16)
    .border({ width: 1, color: p.uid === this.currentUid ? $r('app.color.brand') :
      (p.uid === this.switchingUid ? '#66477EFF' : Color.Transparent) })
    .opacity(this.switchingUid.length > 0 && p.uid !== this.switchingUid ? 0.65 : 1)
    .animation({ duration: 180, curve: Curve.EaseOut })
    .stateStyles({
      normal: {
        .scale({ x: 1, y: 1 })
      },
      pressed: {
        .scale({ x: 0.985, y: 0.985 })
      }
    })
  }
}
