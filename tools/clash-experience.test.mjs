import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
const read = file => readFileSync(new URL('../entry/src/main/ets/' + file, import.meta.url), 'utf8');
const source = read('service/DiagnosticSnapshot.ts');
const build = new Function(stripTypeScriptTypes(source.replace(/export /g, '')) + '; return diagnosticSnapshot;')();
test('diagnostic only exports explicit safe schema, never logs or arbitrary version text', () => {
  const text = build({appVersion:'https://secret/?token=ABC', vpnActive:null, coreConnected:true,
    connectionCount:NaN, uploadBytes:Infinity, downloadBytes:-1, stale:true,
    lastError:'secret password', checks:[{detail:'10.0.0.1'}], logs:'private'});
  const value = JSON.parse(text);
  assert.equal(value.appVersion, 'unknown');
  assert.equal(value.vpn, 'unknown');
  assert.equal(value.connections, 0);
  assert.equal(value.uploadBytes, 0);
  assert.equal(value.downloadBytes, 0);
  assert.doesNotMatch(text,/secret|password|10\.0\.0\.1|private|token/);
  assert.deepEqual(Object.keys(value), ['format','appVersion','vpn','coreConnected','connections','uploadBytes','downloadBytes','stale']);
});
test('diagnostic accepts actual numeric package version and rounds bounded counters', () => {
  const value = JSON.parse(build({appVersion:'0.2.0 (1000009)',vpnActive:false,coreConnected:false,
    connectionCount:2.9,uploadBytes:123,downloadBytes:Number.MAX_VALUE,stale:false}));
  assert.equal(value.appVersion,'0.2.0 (1000009)');
  assert.equal(value.connections,2);
  assert.equal(value.downloadBytes,Number.MAX_SAFE_INTEGER);
  assert.equal(value.vpn,'inactive');
});
test('copy and share use only user visible preview, not original errors or log details', () => {
  const s = read('pages/DiagnosticsPage.ets');
  const exportBlock = s.slice(s.indexOf('  async copyReport()'),s.indexOf('  private clockTime()'));
  assert.match(exportBlock,/createData\(pasteboard\.MIMETYPE_TEXT_PLAIN, this.reportPreview\)/);
  assert.match(exportBlock,/content: this.reportPreview/);
  assert.doesNotMatch(exportBlock,/lastError|check.detail|GetVersion/);
  assert.match(s,/onHidden\(\(\) => this.setPageShown\(false\)\)/);
});
test('connection/log/traffic lifecycle is visibility and foreground aware', () => {
  const connections = read('pages/ConnectionsPage.ets');
  assert.match(connections,/ClashH.appForeground/);
  assert.match(connections,/this.pageShown && this.appForeground/);
  assert.match(connections,/onActiveChanged\(\): void/);
  for (const file of ['LogsPage','TrafficPage']) {
    const s = read('pages/'+file+'.ets');
    assert.match(s,/ClashH.appForeground/);
    assert.match(s,/this.pageShown && this.appForeground/);
    assert.match(s,/onHidden\(\(\) => this.setPageShown\(false\)\)/);
  }
});

test('connections timer is idempotent and foreground loss stops real scheduling', () => {
  const source = read('pages/ConnectionsPage.ets');
  const begin = source.indexOf('  syncVisibility(): void {');
  const end = source.indexOf('  aboutToDisappear()', begin);
  let started = 0;
  let stopped = 0;
  const sync = new Function('setInterval', 'clearInterval', stripTypeScriptTypes(
    'class Fixture {' + source.slice(begin, end) + '}') + '; return Fixture.prototype.syncVisibility;')(
      () => { started++; return 10; }, () => { stopped++; });
  let refreshed = 0;
  const page = {pageShown:true,appForeground:true,timer:-1,refresh:() => { refreshed++; }};
  sync.call(page);
  sync.call(page);
  assert.equal(started,1);
  assert.equal(refreshed,1);
  page.appForeground = false;
  sync.call(page);
  sync.call(page);
  assert.equal(stopped,1);
  assert.equal(page.timer,-1);
  page.appForeground = true;
  sync.call(page);
  assert.equal(started,2);
  page.pageShown = false;
  sync.call(page);
  assert.equal(stopped,2);
});

test('logs observer serializes stop then resume rather than letting stale stop win', async () => {
  const source = read('pages/LogsPage.ets');
  const begin = source.indexOf('  syncVisibility(): void {');
  const end = source.indexOf('  aboutToDisappear()',begin);
  const sync = new Function('ClashClientState','RpcMethod',stripTypeScriptTypes(
    'class Fixture {' + source.slice(begin,end) + '}') + '; return Fixture.prototype.syncVisibility;')(
      {Connected:'connected'}, {SetLogObserver:'set',StopLogObserver:'stop'});
  const calls = [];
  let releaseStop;
  const page = {pageShown:false,appForeground:true,observing:false,observerQueue:Promise.resolve(),messageHandler:() => {},
    client:{getState:() => 'connected',onMessage:() => {},offMessage:() => {},
      request:async method => { calls.push(method); if (method === 'stop') await new Promise(resolve => { releaseStop = resolve; }); }}};
  sync.call(page);
  await Promise.resolve();
  assert.deepEqual(calls,['stop']);
  page.pageShown = true;
  sync.call(page);
  releaseStop();
  await page.observerQueue;
  assert.deepEqual(calls,['stop','set']);
  assert.equal(page.observing,true);
});

test('about release notes point to the tracked public release-notes directory', () => {
  const about = read('pages/AboutPage.ets');
  assert.match(about, /experience_changelog[^\n]*\/tree\/main\/docs\/release-notes/);
  assert.doesNotMatch(about, /\/blob\/main\/CHANGELOG\.md/);
  assert.ok(readFileSync(new URL('../docs/release-notes/v0.2.0.md', import.meta.url), 'utf8').length > 0);
});
