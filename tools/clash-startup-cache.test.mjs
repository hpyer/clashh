import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

const read = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8');
const plain = s => stripTypeScriptTypes(s.replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport /g, ''));

function loadStartupCache() {
  const code = plain(read('service/StartupCache.ets')) +
    ';return { PROVIDER_QUOTA_TTL_MS, buildProxySnapshotPayload, parseProxySnapshotPayload, isProviderQuotaFresh, parseProviderCacheStore, pruneProviderCacheStore };';
  return new Function('fileIo', code)({});
}

test('proxy snapshot round-trips compact group order, selections, hidden flag and latest delay history', () => {
  const cache = loadStartupCache();
  const proxies = {
    Proxy: {
      name: 'Proxy', type: 'Selector', all: ['HK-1', 'JP-1'], now: 'HK-1',
      alive: true, udp: true, uot: false, xudp: false, tfo: false, mptcp: false, smux: false,
      interface: '', dialerProxy: '', routingMark: 0, providerName: '', history: [], extra: { foo: 'bar' }
    },
    Hidden: {
      name: 'Hidden', type: 'URLTest', all: ['JP-1'], now: 'JP-1', hidden: true,
      alive: true, udp: false, uot: false, xudp: false, tfo: false, mptcp: false, smux: false,
      interface: '', dialerProxy: '', routingMark: 0, providerName: '', history: [], extra: {}
    },
    'HK-1': {
      name: 'HK-1', type: 'Shadowsocks', alive: true, udp: true, uot: false, xudp: false,
      tfo: false, mptcp: false, smux: false, interface: '', dialerProxy: '', routingMark: 0,
      providerName: 'subA',
      history: [{ time: 1000, delay: 99 }, { time: 2000, delay: 42 }],
      extra: {}
    },
    'JP-1': {
      name: 'JP-1', type: 'Trojan', alive: true, udp: true, uot: false, xudp: false,
      tfo: false, mptcp: false, smux: false, interface: '', dialerProxy: '', routingMark: 0,
      providerName: 'subA', history: [], extra: {}
    }
  };
  const groups = [proxies.Proxy, proxies.Hidden];
  const payload = cache.buildProxySnapshotPayload('uid-1', 'rule', 'Proxy', groups, proxies, 123456);
  assert.deepEqual(payload.groupOrder, ['Proxy', 'Hidden']);
  assert.equal(payload.proxies['HK-1'].history.length, 1);
  assert.equal(payload.proxies['HK-1'].history[0].delay, 42);

  const hydrated = cache.parseProxySnapshotPayload(JSON.stringify(payload));
  assert.ok(hydrated);
  assert.equal(hydrated.profileUid, 'uid-1');
  assert.equal(hydrated.mode, 'rule');
  assert.equal(hydrated.matchTarget, 'Proxy');
  assert.deepEqual(hydrated.groups.map(g => g.name), ['Proxy', 'Hidden']);
  assert.equal(hydrated.groups[0].now, 'HK-1');
  assert.equal(hydrated.groups[1].hidden, true);
  assert.equal(hydrated.proxies['HK-1'].history[0].delay, 42);

  // Corrupted or wrong version returns null cleanly.
  assert.equal(cache.parseProxySnapshotPayload('{bad'), null);
  assert.equal(cache.parseProxySnapshotPayload(JSON.stringify({ v: 999, profileUid: 'x', proxies: {} })), null);
});

test('provider quota freshness respects TTL and clock rollback', () => {
  const cache = loadStartupCache();
  const now = 1_000_000;
  const fresh = { usedBytes: 100, totalBytes: 1000, fetchedAt: now - 60_000 };
  assert.equal(cache.isProviderQuotaFresh(fresh, now), true);

  const expired = { usedBytes: 100, totalBytes: 1000, fetchedAt: now - cache.PROVIDER_QUOTA_TTL_MS };
  assert.equal(cache.isProviderQuotaFresh(expired, now), false);

  const clockRollback = { usedBytes: 100, totalBytes: 1000, fetchedAt: now + 5000 };
  assert.equal(cache.isProviderQuotaFresh(clockRollback, now), false);

  const zeroTotal = { usedBytes: 0, totalBytes: 0, fetchedAt: now - 1000 };
  assert.equal(cache.isProviderQuotaFresh(zeroTotal, now), false);
});

test('provider cache store parses quotas with preferGet and prunes oldest profiles beyond cap', () => {
  const cache = loadStartupCache();
  const profiles = {};
  for (let i = 0; i < 10; i++) {
    profiles['p' + i] = {
      savedAt: 1000 + i * 10,
      providers: [{
        name: 'sub' + i, iconText: 'S', vehicleType: 'HTTP',
        nodeCount: 20, updatedAt: 1000, usedBytes: 50, totalBytes: 500
      }],
      quotas: {
        ['sub' + i]: { usedBytes: 50, totalBytes: 500, fetchedAt: 1000 + i, preferGet: i % 2 === 0 }
      }
    };
  }
  const parsed = cache.parseProviderCacheStore(JSON.stringify({ v: 1, profiles }));
  assert.equal(parsed.profiles.p0.quotas.sub0.preferGet, true);
  assert.equal(parsed.profiles.p1.quotas.sub1.preferGet, false);

  const pruned = cache.pruneProviderCacheStore(parsed);
  const kept = Object.keys(pruned.profiles);
  assert.equal(kept.length, 8);
  assert.equal(pruned.profiles.p0, undefined);
  assert.equal(pruned.profiles.p1, undefined);
  assert.ok(pruned.profiles.p9);
});
