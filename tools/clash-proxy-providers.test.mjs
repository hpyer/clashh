import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

function read(relPath) {
  return readFileSync(new URL(`../${relPath}`, import.meta.url), 'utf8');
}

function loadExternalProvider() {
  const src = read('entry/src/main/ets/service/ExternalProvider.ets');
  const js = stripTypeScriptTypes(src.replace(/\bexport /g, ''));
  return new Function(js + '\nreturn { parseExternalProviders, isProviderUpdatable, formatProviderBytes };')();
}

test('parseExternalProviders filters Compatible/unnamed entries, sorts by name and normalizes subscriptionInfo', () => {
  const { parseExternalProviders, isProviderUpdatable } = loadExternalProvider();
  const raw = JSON.stringify([
    { name: 'default', type: 'proxy', vehicleType: 'Compatible', proxies: ['A'] },
    { name: 'zeta', type: 'proxy', vehicleType: 'File', proxies: ['N1', 'N2'], updatedAt: 1700000000 },
    {
      name: 'alpha',
      type: 'proxy',
      vehicleType: 'HTTP',
      proxies: ['N3'],
      updatedAt: '2026-12-28T10:00:00Z',
      subscriptionInfo: { Upload: 1024, Download: 2048, Total: 10240, Expire: 1800000000 }
    },
    { name: '   ', type: 'proxy', vehicleType: 'HTTP', proxies: ['Bad'] }
  ]);
  const items = parseExternalProviders(raw);
  assert.equal(items.length, 2);
  assert.equal(items[0].name, 'alpha');
  assert.equal(items[0].nodeCount, 1);
  assert.equal(isProviderUpdatable(items[0]), true);
  assert.deepEqual(items[0].subscriptionInfo, { upload: 1024, download: 2048, total: 10240, expire: 1800000000 });
  assert.equal(items[1].name, 'zeta');
  assert.equal(items[1].nodeCount, 2);
  assert.equal(items[1].updatedAt, 1700000000000);
  assert.equal(isProviderUpdatable(items[1]), false);
  assert.deepEqual(parseExternalProviders('not-json'), []);
});

test('ConfigurationPage guards manual HTTP provider updates against tab/profile/lifecycle switches', () => {
  const src = read('entry/src/main/ets/pages/ConfigurationPage.ets');
  assert.match(src, /RpcMethod\.UpdateProvider/);
  assert.match(src, /provider\.vehicleType !== 'HTTP'/);
  assert.match(src, /providerUpdateEpoch/);
  assert.match(src, /updateEpoch !== this\.providerUpdateEpoch \|\| profileUid !== this\.currentUid/);
  assert.match(src, /config_provider_updated/);
  assert.match(src, /config_providers_updated/);
  assert.match(src, /config_providers_update_partial/);
  assert.match(src, /refreshAllProviders\(\)/);
  assert.match(src, /config_provider_update_failed/);
  assert.match(src, /config_provider_core_unavailable/);
});
