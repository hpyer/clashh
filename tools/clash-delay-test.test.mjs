import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

const readEts = (path) => readFileSync(new URL('../entry/src/main/ets/' + path, import.meta.url), 'utf8');
const plain = (src) => stripTypeScriptTypes(
  src.replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport /g, ''),
  { mode: 'transform' }
);

const GROUP_TYPES = new Set(['Selector', 'URLTest', 'Fallback', 'LoadBalance', 'Relay']);

function loadProxyViewModel(clientInstance) {
  const bindings = {
    I18n: { t: (key) => key },
    ClashClient: { getInstance: () => clientInstance },
    RpcMethod: {
      HealthCheck: 6,
      HealthCheckBatch: 32,
      QueryProxyGroup: 4,
      ChangeProxy: 5,
      SetOptionState: 20
    },
    isProxyGroup: (type) => GROUP_TYPES.has(type),
    ProfileRepository: class {},
    ensureCoreProfile: async () => clientInstance,
    waitForPreviewReadLease: async () => 1,
    releaseProfileLease: () => {},
    beginDelayProbeUse: () => {},
    endDelayProbeUse: () => {},
    saveRuntimeMode: async () => {},
    notifyProxyModeChanged: () => {},
    readProxySnapshotCache: async () => null,
    writeProxySnapshotCache: async () => {},
    clearProxySnapshotCache: async () => {}
  };
  return new Function(
    ...Object.keys(bindings),
    plain(readEts('viewmodel/ProxyViewModel.ets')) +
      ';return { ProxyViewModel, DELAY_TEST_CONCURRENCY, collectGroupDelayTargets, collectAllDelayTargets, resolveDelayTarget };'
  )(...Object.values(bindings));
}

function loadHomeDataSource() {
  const DataSource = new Function(
    plain(readEts('viewmodel/HomeProxyListDataSource.ets')) + '\nreturn HomeProxyListDataSource;'
  )();
  const mainProxyPlan = new Function(
    plain(readEts('viewmodel/MainProxyPlan.ets')) + '\nreturn mainProxyPlan;'
  )();
  return { DataSource, mainProxyPlan };
}

test('batch delay test uses bounded sliding-window concurrency and updates UI incrementally without polling QueryProxyGroup', async () => {
  const inFlight = new Map();
  let currentConcurrency = 0;
  let maxConcurrency = 0;
  let queryGroupCalls = 0;
  const startedOrder = [];

  const client = {
    request(method, params) {
      if (method === 4) {
        queryGroupCalls++;
        return Promise.resolve(JSON.stringify({ proxies: vm.proxies, mode: 'rule' }));
      }
      assert.equal(method, 6, 'must dispatch individual HealthCheck RPCs instead of one huge batch RPC');
      const name = params[0];
      startedOrder.push(name);
      currentConcurrency++;
      if (currentConcurrency > maxConcurrency) maxConcurrency = currentConcurrency;
      return new Promise((resolve, reject) => {
        inFlight.set(name, {
          resolve: (val) => { currentConcurrency--; inFlight.delete(name); resolve(val); },
          reject: (err) => { currentConcurrency--; inFlight.delete(name); reject(err); }
        });
      });
    }
  };

  const { ProxyViewModel, DELAY_TEST_CONCURRENCY } = loadProxyViewModel(client);
  const vm = new ProxyViewModel();
  const nodes = Array.from({ length: DELAY_TEST_CONCURRENCY + 6 }, (_, i) => `Node-${i}`);
  vm.proxies = Object.fromEntries(nodes.map((n) => [n, { name: n, type: 'Vless', history: [] }]));
  const manualGroup = { name: '手动选择', type: 'Selector', now: 'Node-0', all: ['DIRECT', 'REJECT', ...nodes] };
  vm.groups = [manualGroup];

  const run = vm.testGroup(manualGroup);
  await Promise.resolve();

  // 内置策略被跳过，且并发严格受限于 DELAY_TEST_CONCURRENCY
  assert.equal(maxConcurrency, DELAY_TEST_CONCURRENCY);
  assert.deepEqual(startedOrder, nodes.slice(0, DELAY_TEST_CONCURRENCY));
  assert.equal(queryGroupCalls, 0, 'must not poll QueryProxyGroup during active delay test');

  // 第 1 个节点先测完：立即反映为 fresh，且立刻补位下一个节点（不被慢节点阻塞）
  inFlight.get('Node-1').resolve(JSON.stringify({ delay: 88 }));
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
  assert.equal(vm.delayDisplay('Node-1', Date.now()).state, 'fresh');
  assert.equal(vm.delayDisplay('Node-1', Date.now()).value, 88);
  assert.equal(vm.delayDisplay('Node-0', Date.now()).state, 'testing');
  assert.equal(startedOrder.includes(`Node-${DELAY_TEST_CONCURRENCY}`), true, 'fast node frees worker slot immediately');

  // 单节点 RPC 失败只影响该节点（标记为探测失败 error），不把同组其他节点覆写成超时
  inFlight.get('Node-2').reject(new Error('rpc timeout'));
  // 内核返回 timeout 故障时标记为 timeout
  inFlight.get('Node-3').resolve(JSON.stringify({ delay: 0, failure: 'timeout' }));
  await Promise.resolve();
  await Promise.resolve();
  assert.equal(vm.delayDisplay('Node-2', Date.now()).state, 'error');
  assert.equal(vm.delayDisplay('Node-3', Date.now()).state, 'timeout');
  assert.equal(vm.delayDisplay('Node-1', Date.now()).state, 'fresh');
  assert.equal(vm.delayDisplay('Node-1', Date.now()).value, 88);

  // 放行其余所有节点
  while (inFlight.size > 0) {
    for (const [name, ctl] of Array.from(inFlight.entries())) {
      ctl.resolve(JSON.stringify({ delay: 120 }));
    }
    await Promise.resolve();
    await Promise.resolve();
  }
  await run;

  assert.equal(maxConcurrency, DELAY_TEST_CONCURRENCY);
  assert.equal(queryGroupCalls, 1, 'only refreshes QueryProxyGroup once after batch completes');
  assert.equal(vm.delayDisplay('Node-1', Date.now()).value, 88);
  assert.equal(vm.delayDisplay('Node-2', Date.now()).state, 'error');
  assert.equal(vm.delayDisplay('Node-3', Date.now()).state, 'timeout');
  assert.equal(vm.delayDisplay('Node-9', Date.now()).value, 120);
  assert.equal(vm.delayDisplay('DIRECT', Date.now()).state, 'unknown');
  assert.equal(vm.delayDisplay('REJECT', Date.now()).state, 'unknown');
});

test('testAllGroups recursively expands nested and hidden groups into deduplicated real nodes and syncs latency across all groups', async () => {
  const tested = [];
  const client = {
    request(method, params) {
      if (method === 4) {
        return Promise.resolve(JSON.stringify({ proxies: vm.proxies, mode: 'rule' }));
      }
      tested.push(params[0]);
      const table = { 'HK-1': 45, 'US-1': 180, 'JP-1': 95 };
      return Promise.resolve(JSON.stringify({ delay: table[params[0]] ?? -1 }));
    }
  };

  const { ProxyViewModel } = loadProxyViewModel(client);
  const vm = new ProxyViewModel();
  const hkGroup = { name: '香港节点', type: 'URLTest', now: 'HK-1', all: ['HK-1'], hidden: true };
  const manualGroup = { name: '手动选择', type: 'Selector', now: 'HK-1', all: ['HK-1', 'US-1', 'JP-1', 'DIRECT'] };
  const rootGroup = { name: '节点选择', type: 'Selector', now: '手动选择', all: ['手动选择', '香港节点', 'REJECT'] };

  vm.proxies = {
    '节点选择': rootGroup,
    '手动选择': manualGroup,
    '香港节点': hkGroup,
    'HK-1': { name: 'HK-1', type: 'Vless', history: [] },
    'US-1': { name: 'US-1', type: 'Trojan', history: [] },
    'JP-1': { name: 'JP-1', type: 'Shadowsocks', history: [] },
    'DIRECT': { name: 'DIRECT', type: 'Direct', history: [] },
    'REJECT': { name: 'REJECT', type: 'Reject', history: [] }
  };
  vm.groups = [rootGroup, manualGroup, hkGroup];

  // 只传入可见分组（不含隐藏的 香港节点），仍应递归覆盖真实节点且不重复测分组名
  await vm.testAllGroups([rootGroup, manualGroup]);
  assert.deepEqual(tested.sort(), ['HK-1', 'JP-1', 'US-1']);

  // 通过 HomeProxyListDataSource 验证：组头、父组中的子组行、手动选择下的节点行延迟完全同步
  const { DataSource, mainProxyPlan } = loadHomeDataSource();
  const plan = mainProxyPlan(vm.groups, vm.proxies, 'rule', '', '');
  const ds = new DataSource();
  const now = Date.now();
  ds.update(
    [rootGroup, manualGroup, hkGroup],
    vm.proxies,
    new Set(['节点选择', '手动选择', '香港节点']),
    '',
    (name) => vm.delayDisplay(name, now),
    plan.routes,
    true
  );

  const rows = Array.from({ length: ds.totalCount() }, (_, i) => ds.getData(i));
  const rowOf = (kind, group, name = group) => rows.find((r) => r.kind === kind && r.group === group && r.name === name);

  assert.equal(rowOf('group', '手动选择').delay, 45);
  assert.equal(rowOf('node', '手动选择', 'HK-1').delay, 45);
  assert.equal(rowOf('node', '香港节点', 'HK-1').delay, 45);
  assert.equal(rowOf('node', '节点选择', '手动选择').delay, 45);
  assert.equal(rowOf('node', '节点选择', '香港节点').delay, 45);
  assert.equal(rowOf('node', '节点选择', 'REJECT').delayState, 'unknown');
});

test('ClashClient serializes concurrent LocalSocket send calls without overlapping', async () => {
  const framingSrc = readFileSync(new URL('../proxy_core/src/main/ets/core/RpcFraming.ets', import.meta.url), 'utf8');
  const clientSrc = readFileSync(new URL('../proxy_core/src/main/ets/core/ClashClient.ets', import.meta.url), 'utf8');
  const framingMod = new Function(
    'I18n',
    plain(framingSrc) + ';return { encodeFrame, RpcFrameDecoder, RpcFrameError, RpcFrameErrorCode, RPC_MAX_FRAME_BYTES, socketMessageBytes };'
  )({ t: (k) => k });

  let activeSends = 0;
  let maxConcurrentSends = 0;
  const sentFrames = [];
  const listeners = {};
  const fakeSocket = {
    async connect() {},
    on(event, cb) { listeners[event] = cb; },
    off(event) { delete listeners[event]; },
    async close() {},
    send(opts) {
      activeSends++;
      if (activeSends > maxConcurrentSends) maxConcurrentSends = activeSends;
      return new Promise((resolve) => {
        setTimeout(() => {
          const text = new TextDecoder().decode(new Uint8Array(opts.data)).trim();
          sentFrames.push(JSON.parse(text));
          activeSends--;
          resolve();
        }, 5);
      });
    }
  };

  const { ClashClient } = new Function(
    'socket', 'common', 'I18n', 'RpcMethod',
    'encodeFrame', 'RpcFrameDecoder', 'RpcFrameError', 'RpcFrameErrorCode', 'RPC_MAX_FRAME_BYTES', 'socketMessageBytes',
    plain(clientSrc) + ';return { ClashClient };'
  )(
    { constructLocalSocketInstance: () => fakeSocket },
    {},
    { t: (k) => k },
    { HealthCheck: 6, 6: 'HealthCheck' },
    framingMod.encodeFrame,
    framingMod.RpcFrameDecoder,
    framingMod.RpcFrameError,
    framingMod.RpcFrameErrorCode,
    framingMod.RPC_MAX_FRAME_BYTES,
    framingMod.socketMessageBytes
  );

  const client = ClashClient.getInstance();
  await client.connect({ filesDir: '/tmp' });
  const reqs = ['A', 'B', 'C', 'D'].map((name) => client.request(6, [name], 2000));
  await new Promise((r) => setTimeout(r, 40));

  assert.equal(maxConcurrentSends, 1, 'LocalSocket.send must never overlap concurrently');
  assert.deepEqual(sentFrames.map((f) => f.params[0]), ['A', 'B', 'C', 'D']);

  // 回传响应以干净结束所有挂起请求
  const replyPayload = sentFrames
    .map((f) => JSON.stringify({ key: f.key, method: 6, result: '{"delay":55}' }) + '\n')
    .join('');
  const encoded = new TextEncoder().encode(replyPayload);
  listeners.message({ message: encoded.buffer, size: encoded.byteLength });
  const results = await Promise.all(reqs);
  assert.deepEqual(results, ['{"delay":55}', '{"delay":55}', '{"delay":55}', '{"delay":55}']);
  await client.disconnect();
});

test('testNodes retries cold-start timeouts once with bounded auto-probe concurrency', async () => {
  const attempts = new Map();
  const client = {
    request(method, params) {
      if (method === 4) {
        return Promise.resolve(JSON.stringify({ proxies: vm.proxies, mode: 'rule' }));
      }
      const name = params[0];
      const count = (attempts.get(name) ?? 0) + 1;
      attempts.set(name, count);
      if (name === 'ColdNode' && count === 1) {
        return Promise.resolve(JSON.stringify({ delay: 0, failure: 'timeout' }));
      }
      return Promise.resolve(JSON.stringify({ delay: name === 'ColdNode' ? 92 : 45 }));
    }
  };

  const { ProxyViewModel } = loadProxyViewModel(client);
  const vm = new ProxyViewModel();
  vm.proxies = {
    ColdNode: { name: 'ColdNode', type: 'Vless', history: [] },
    WarmNode: { name: 'WarmNode', type: 'Trojan', history: [] }
  };
  await vm.testNodes(['ColdNode', 'WarmNode']);
  assert.equal(attempts.get('WarmNode'), 1);
  assert.equal(attempts.get('ColdNode'), 2);
  assert.equal(vm.delayDisplay('WarmNode', Date.now()).value, 45);
  assert.equal(vm.delayDisplay('ColdNode', Date.now()).state, 'fresh');
  assert.equal(vm.delayDisplay('ColdNode', Date.now()).value, 92);
});

test('multiple groups share pending probes and isolate ambiguous supplier node latencies by group', async () => {
  const calls = [];
  const inFlight = new Map();
  const proxies = {
    GroupA: { name: 'GroupA', type: 'Selector', now: 'Shared', all: ['Shared', 'Common'] },
    GroupB: { name: 'GroupB', type: 'Selector', now: 'Shared', all: ['Shared', 'Common', 'Extra'] },
    GroupC: { name: 'GroupC', type: 'Selector', now: 'Common', all: ['Common'] },
    Shared: { name: 'Shared', type: 'Vless', history: [] },
    Common: { name: 'Common', type: 'Trojan', history: [] },
    Extra: { name: 'Extra', type: 'Shadowsocks', history: [] }
  };
  const client = {
    request(method, params) {
      if (method === 4) {
        return Promise.resolve(JSON.stringify({
          proxies,
          mode: 'rule',
          ambiguousProxyNames: ['Shared'],
          scopedProxies: {
            GroupA: { Shared: { name: 'Shared', type: 'Vless', history: [] } },
            GroupB: { Shared: { name: 'Shared', type: 'Vless', history: [] } }
          }
        }));
      }
      const key = `${params[1] ?? ''}|${params[0]}`;
      calls.push(key);
      return new Promise((resolve) => {
        inFlight.set(key, resolve);
      });
    }
  };

  const { ProxyViewModel } = loadProxyViewModel(client);
  const vm = new ProxyViewModel();
  await vm.queryGroups();

  const runA = vm.testGroup(vm.groups.find((g) => g.name === 'GroupA'));
  const runB = vm.testGroup(vm.groups.find((g) => g.name === 'GroupB'));
  await Promise.resolve();

  // Common 非歧义节点跨组共享同一次测速；Shared 歧义节点按组独立测速；GroupC 被完全覆盖同步显示测速中
  assert.equal(calls.filter((k) => k.endsWith('|Common')).length, 1);
  assert.equal(calls.includes('GroupA|Shared'), true);
  assert.equal(calls.includes('GroupB|Shared'), true);
  assert.equal(vm.testingGroups.has('GroupA'), true);
  assert.equal(vm.testingGroups.has('GroupB'), true);
  assert.equal(vm.testingGroups.has('GroupC'), true);

  inFlight.get('GroupA|Shared')(JSON.stringify({ delay: 33 }));
  inFlight.get('GroupB|Shared')(JSON.stringify({ delay: 199 }));
  inFlight.get('GroupA|Common')(JSON.stringify({ delay: 55 }));
  inFlight.get('GroupB|Extra')(JSON.stringify({ delay: 77 }));
  await Promise.all([runA, runB]);

  const now = Date.now();
  assert.equal(vm.delayDisplay('Shared', now, 'GroupA').value, 33);
  assert.equal(vm.delayDisplay('Shared', now, 'GroupB').value, 199);
  assert.equal(vm.delayDisplay('Shared', now).state, 'unknown');
  assert.equal(vm.delayDisplay('Common', now, 'GroupA').value, 55);
  assert.equal(vm.delayDisplay('Common', now, 'GroupB').value, 55);
  assert.equal(vm.delayDisplay('Extra', now, 'GroupB').value, 77);
});
