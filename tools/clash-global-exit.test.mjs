import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import test from 'node:test';

const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8');
const readEts = path => read('entry/src/main/ets/' + path);
const plain = source => stripTypeScriptTypes(source
  .replace(/^import[\s\S]*?;\n/gm, '')
  .replace(/\bexport /g, ''));

const policy = new Function(plain(readEts('service/GlobalExitPolicy.ets')) +
  ';return {parseRuntimeProxySnapshot,resolveExitLeaf,primaryRuleSelection,resolveGlobalExit};')();

// 与内核运行态 JSON 的结构一致；规则主组为 Rules，GLOBAL.now 故意仍是默认 DIRECT。
function runtimeTable() {
  return {
    GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'REJECT', 'Auto', 'Rules', 'node-a', 'node-b']},
    Auto: {name: 'Auto', type: 'URLTest', now: 'node-a', all: ['node-a', 'node-b']},
    Rules: {name: 'Rules', type: 'Selector', now: 'node-b', all: ['DIRECT', 'REJECT', 'Auto', 'node-a', 'node-b']},
    DIRECT: {name: 'DIRECT', type: 'Direct'},
    REJECT: {name: 'REJECT', type: 'Reject'},
    'node-a': {name: 'node-a', type: 'Socks5'},
    'node-b': {name: 'node-b', type: 'Socks5'},
  };
}

test('GLOBAL snapshot parser accepts both runtime envelopes and rejects malformed input', () => {
  const table = runtimeTable();
  assert.deepEqual(policy.parseRuntimeProxySnapshot(JSON.stringify({mode: 'global', proxies: table})), table);
  assert.deepEqual(policy.parseRuntimeProxySnapshot(JSON.stringify(table)), table);
  for (const raw of ['', '{', 'null', '[]', '42', '{"proxies":null}', '{"proxies":[]}', '"text"']) {
    assert.equal(policy.parseRuntimeProxySnapshot(raw), null, 'must reject ' + raw);
  }
});

test('first Global switch inherits the current usable rule route even while GLOBAL.now is still DIRECT', () => {
  const table = runtimeTable();
  const before = JSON.stringify(table);
  for (const saved of [{}, {Rules: 'node-b'}, {GLOBAL: ''}, {Rules: 'DIRECT', DIRECT: 'ignored'}]) {
    const decision = policy.resolveGlobalExit(table, saved);
    assert.deepEqual(decision, {source: 'inherited', name: 'node-b'});
  }
  assert.equal(policy.resolveExitLeaf(table, 'node-b'), 'node-b');
  assert.equal(JSON.stringify(table), before, 'deriving an exit must not mutate runtime state');
});

test('inherited selector group is validated through its selected real leaf', () => {
  const table = runtimeTable();
  table.Rules.now = 'Auto';
  table.Auto.now = 'node-b';
  const decision = policy.resolveGlobalExit(table, {});
  assert.deepEqual(decision, {source: 'inherited', name: 'Auto'});
  assert.equal(policy.resolveExitLeaf(table, decision.name), 'node-b');

  // 未测速不等于不可用；有真实选择即可继承，不读取延迟或 alive。
  table['node-b'].alive = false;
  table['node-b'].history = [];
  assert.deepEqual(policy.resolveGlobalExit(table, {}), {source: 'inherited', name: 'Auto'});
});

test('the first non-GLOBAL unreferenced rule group is the primary group', () => {
  const table = runtimeTable();
  assert.equal(policy.primaryRuleSelection(table), 'node-b');
  table.Rules.now = 'Auto';
  assert.equal(policy.primaryRuleSelection(table), 'Auto');

  // 所有组都被引用时，与首页/卡片相同，退回第一个非 GLOBAL 组。
  const cyclic = {
    GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'A', 'B']},
    A: {name: 'A', type: 'Selector', now: 'B', all: ['B']},
    B: {name: 'B', type: 'Selector', now: 'A', all: ['A']},
    DIRECT: {name: 'DIRECT', type: 'Direct'},
  };
  assert.equal(policy.primaryRuleSelection(cyclic), 'B');
  assert.deepEqual(policy.resolveGlobalExit(cyclic, {}), {source: 'unavailable', name: ''});
});

test('proxy-providers groups whose leaf nodes are not in top-level proxies map still resolve for Global mode', () => {
  const providerTable = {
    GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'REJECT', '节点选择', '国内直连']},
    '国内直连': {name: '国内直连', type: 'Selector', now: 'DIRECT', all: ['DIRECT', '节点选择']},
    '节点选择': {name: '节点选择', type: 'Selector', now: '自动选择', all: ['自动选择', '香港 01', '新加坡 01']},
    '自动选择': {name: '自动选择', type: 'URLTest', now: '香港 01', all: ['香港 01', '新加坡 01'], hidden: true},
    DIRECT: {name: 'DIRECT', type: 'Direct'},
    REJECT: {name: 'REJECT', type: 'Reject'},
  };
  assert.equal(policy.resolveExitLeaf(providerTable, '节点选择'), '香港 01');
  assert.deepEqual(policy.resolveGlobalExit(providerTable, {}), {source: 'inherited', name: '节点选择'});
});

test('multi-group subscription with unreferenced DIRECT/REJECT groups inherits referenced main Selector', () => {
  const sub = {
    GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'REJECT', 'AdBlock', 'Domestic', 'Proxy', 'Streaming', 'hk-1']},
    AdBlock: {name: 'AdBlock', type: 'Selector', now: 'REJECT', all: ['REJECT', 'DIRECT']},
    Domestic: {name: 'Domestic', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'Proxy']},
    Streaming: {name: 'Streaming', type: 'Selector', now: 'Proxy', all: ['Proxy', 'hk-1']},
    Proxy: {name: 'Proxy', type: 'Selector', now: 'hk-1', all: ['hk-1', 'DIRECT']},
    DIRECT: {name: 'DIRECT', type: 'Direct'},
    REJECT: {name: 'REJECT', type: 'Reject'},
    'hk-1': {name: 'hk-1', type: 'Vless'},
  };
  assert.deepEqual(policy.resolveGlobalExit(sub, {}), {source: 'inherited', name: 'Proxy'});

  // Even when all unreferenced groups currently point to DIRECT/REJECT, a referenced Selector's usable exit is inherited.
  sub.Streaming.now = 'DIRECT';
  assert.deepEqual(policy.resolveGlobalExit(sub, {}), {source: 'inherited', name: 'hk-1'});
});

test('automatic inheritance rejects built-in policy endpoints, missing nodes and cycles', () => {
  for (const selected of ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'PASS-RULE', 'COMPATIBLE', 'removed-node', '', 'Rules']) {
    const table = runtimeTable();
    table.Rules.now = selected;
    assert.deepEqual(policy.resolveGlobalExit(table, {}), {source: 'unavailable', name: ''}, 'choice=' + selected);
  }
  const nestedDirect = runtimeTable();
  nestedDirect.Rules.now = 'Auto';
  nestedDirect.Auto.now = 'DIRECT';
  assert.deepEqual(policy.resolveGlobalExit(nestedDirect, {}), {source: 'unavailable', name: ''});

  const cycle = runtimeTable();
  cycle.Rules.now = 'Auto';
  cycle.Auto.now = 'Rules';
  assert.deepEqual(policy.resolveGlobalExit(cycle, {}), {source: 'unavailable', name: ''});

  const noGroups = {GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'REJECT']}, DIRECT: {type: 'Direct'}, REJECT: {type: 'Reject'}};
  assert.deepEqual(policy.resolveGlobalExit(noGroups, {}), {source: 'unavailable', name: ''});
  assert.deepEqual(policy.resolveGlobalExit({}, {}), {source: 'unavailable', name: ''});
});

test('hidden group not in GLOBAL unwraps to its usable direct GLOBAL leaf', () => {
  const table = runtimeTable();
  table.Hidden = {name: 'Hidden', type: 'Fallback', now: 'node-a', all: ['node-a', 'node-b']};
  table.Rules.now = 'Hidden';
  table.Rules.all.push('Hidden');
  assert.equal(policy.resolveExitLeaf(table, 'Hidden'), 'node-a');
  assert.deepEqual(policy.resolveGlobalExit(table, {}), {source: 'inherited', name: 'node-a'});

  // If neither the hidden group, its leaf, nor the selector is in GLOBAL, it remains unavailable.
  const isolated = runtimeTable();
  isolated.GLOBAL.all = ['DIRECT', 'REJECT'];
  isolated.Hidden = {name: 'Hidden', type: 'Fallback', now: 'node-a', all: ['node-a']};
  isolated.Rules.now = 'Hidden';
  assert.deepEqual(policy.resolveGlobalExit(isolated, {}), {source: 'unavailable', name: ''});
});

test('manual Global choices are preserved, including explicit DIRECT/REJECT, without falling back', () => {
  for (const manual of ['node-b', 'DIRECT', 'REJECT', 'Auto']) {
    const table = runtimeTable();
    table.Rules.now = 'node-a';
    assert.deepEqual(policy.resolveGlobalExit(table, {GLOBAL: manual, Rules: 'node-a'}), {source: 'manual', name: manual});
  }
  const stale = runtimeTable();
  stale.Rules.now = 'node-b';
  assert.deepEqual(policy.resolveGlobalExit(stale, {GLOBAL: 'removed-node'}), {source: 'saved-unavailable', name: ''});
  assert.deepEqual(policy.resolveGlobalExit(stale, {GLOBAL: 'GLOBAL'}), {source: 'saved-unavailable', name: ''});
});

// 直接加载真实 ProxyViewModel.setMode，使用模拟 RPC/偏好存储验证副作用顺序。
function vmFixture(options = {}) {
  let vm;
  let oldQuery = null;
  const calls = [];
  const snapshots = [];
  const warnings = [];
  const actualReply = JSON.stringify({mode: 'global', proxies: {
    GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'Auto', all: ['DIRECT', 'Auto']},
    Auto: {name: 'Auto', type: 'Fallback', now: 'node-b', all: ['node-b']},
    'node-b': {name: 'node-b', type: 'Socks5'},
  }});
  const client = {request: async (method, args) => {
    if (method === 'SetOptionState') {
      calls.push('set:' + JSON.parse(args[0]).mode);
      if (options.setModeError) throw options.setModeError;
      return JSON.stringify({status: 'ok'});
    }
    if (method === 'QueryProxyGroup') {
      if (options.deferredOldQuery && oldQuery === null) {
        let resolve;
        let reject;
        const promise = new Promise((a, b) => {resolve = a; reject = b;});
        oldQuery = {promise, resolve, reject};
        calls.push('query:old');
        return promise;
      }
      calls.push('query:new');
      if (options.queryError) throw options.queryError;
      return actualReply;
    }
    throw new Error('unexpected RPC ' + method);
  }};
  const originalWarn = console.warn;
  console.warn = (...parts) => warnings.push(parts.join(' '));
  const bindings = {
    ClashClient: {getInstance: () => client},
    RpcMethod: {SetOptionState: 'SetOptionState', QueryProxyGroup: 'QueryProxyGroup'},
    I18n: {t: (key, ...args) => key + (args.length ? ': ' + args.join(' ') : '')},
    isProxyGroup: type => ['Selector', 'URLTest', 'Fallback', 'LoadBalance'].includes(type),
    ProfileRepository: class {},
    saveRuntimeMode: async (_context, mode) => {
      calls.push('persist:' + mode);
      if (options.saveError) throw options.saveError;
    },
    notifyProxyModeChanged: () => calls.push('publish:' + vm.mode + ':' + currentGlobal(vm)),
  };
  const VM = new Function(...Object.keys(bindings), plain(readEts('viewmodel/ProxyViewModel.ets')) + ';return ProxyViewModel;')(...Object.values(bindings));
  vm = new VM();
  vm.mode = 'rule';
  vm.context = {};
  vm.loading = true;
  vm.groups = [
    {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'Auto', 'node-a']},
    {name: 'Rules', type: 'Selector', now: 'node-a', all: ['DIRECT', 'node-a']},
  ];
  vm.proxies = {};
  vm.onChange = () => snapshots.push({mode: vm.mode, global: currentGlobal(vm)});
  return {vm, client, calls, snapshots, warnings, get oldQuery() {return oldQuery;}, restore: () => {console.warn = originalWarn;}};
}

function currentGlobal(vm) {
  const group = vm.groups.find(item => item.name === 'GLOBAL');
  return group ? group.now : null;
}

test('mode RPC success immediately refreshes actual GLOBAL.now and publishes before persistence', async () => {
  const f = vmFixture();
  try {
    await f.vm.setMode('global');
    assert.deepEqual(f.calls, ['set:global', 'query:new', 'publish:global:Auto', 'persist:global']);
    assert.equal(f.vm.mode, 'global');
    assert.equal(currentGlobal(f.vm), 'Auto');
    assert.equal(f.vm.groups.length, 2);
    assert.equal(f.vm.groups.some(group => group.name === 'Rules'), false);
    assert.deepEqual(f.snapshots.at(-1), {mode: 'global', global: 'Auto'});
    assert.deepEqual(f.warnings, []);
  } finally {
    f.restore();
  }
});

test('rejected Global switch keeps rule mode and old display, and emits no refresh or persistence', async () => {
  const coreError = new Error('没有可用的出口节点，已保留当前模式');
  const f = vmFixture({setModeError: coreError});
  try {
    const oldGroups = f.vm.groups;
    await assert.rejects(f.vm.setMode('global'), error => error === coreError);
    assert.deepEqual(f.calls, ['set:global']);
    assert.deepEqual(f.snapshots, []);
    assert.equal(f.vm.mode, 'rule');
    assert.equal(f.vm.groups, oldGroups);
    assert.equal(currentGlobal(f.vm), 'DIRECT');
  } finally {
    f.restore();
  }
});

test('preference write failure cannot undo or delay the already confirmed switch and refresh', async () => {
  const f = vmFixture({saveError: new Error('disk unavailable')});
  try {
    await f.vm.setMode('global');
    assert.deepEqual(f.calls, ['set:global', 'query:new', 'publish:global:Auto', 'persist:global']);
    assert.equal(f.vm.mode, 'global');
    assert.equal(currentGlobal(f.vm), 'Auto');
    assert.equal(f.warnings.some(line => line.includes('持久化失败')), true);
  } finally {
    f.restore();
  }
});

test('a late pre-switch query cannot overwrite refreshed GLOBAL.now with DIRECT', async () => {
  const f = vmFixture({deferredOldQuery: true});
  try {
    const oldEpoch = f.vm.refreshEpoch;
    const oldQuery = f.vm.queryGroups(oldEpoch, f.client);
    await f.vm.setMode('global');
    assert.deepEqual(f.calls, ['query:old', 'set:global', 'query:new', 'publish:global:Auto', 'persist:global']);
    assert.equal(currentGlobal(f.vm), 'Auto');
    f.oldQuery.resolve(JSON.stringify({mode: 'rule', proxies: {
      GLOBAL: {name: 'GLOBAL', type: 'Selector', now: 'DIRECT', all: ['DIRECT', 'node-a']},
      Rules: {name: 'Rules', type: 'Selector', now: 'node-a', all: ['node-a']},
      'node-a': {name: 'node-a', type: 'Socks5'},
    }}));
    await oldQuery;
    assert.equal(f.vm.mode, 'global');
    assert.equal(currentGlobal(f.vm), 'Auto');
    assert.equal(f.vm.groups.some(group => group.name === 'Rules'), false);
  } finally {
    f.restore();
  }
});

test('mode event revision increases monotonically and starts from zero when absent', () => {
  const key = 'ClashH.proxyModeEpoch';
  let revision = undefined;
  let writes = 0;
  const appStorage = {
    get: requested => {assert.equal(requested, key); return revision;},
    setOrCreate: (requested, value) => {assert.equal(requested, key); revision = value; writes++;},
  };
  const events = new Function('AppStorage', plain(readEts('service/ProxyModeEvents.ets')) + ';return {PROXY_MODE_EPOCH_KEY,notifyProxyModeChanged};')(appStorage);
  assert.equal(events.PROXY_MODE_EPOCH_KEY, key);
  events.notifyProxyModeChanged();
  assert.equal(revision, 1);
  assert.equal(writes, 1);
  events.notifyProxyModeChanged();
  assert.equal(revision, 2);
  assert.equal(writes, 2);
});
