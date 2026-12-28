import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import test from 'node:test';

function load(path, symbol, http = {}) {
  const src = readFileSync(new URL('../entry/src/main/ets/' + path + '.ets', import.meta.url),'utf8');
  return new Function('http', stripTypeScriptTypes(src.replace(/^import .*;$/gm,'').replace(/\bexport /g,'')) +
    '\nreturn ' + symbol)(http);
}
const plan = load('viewmodel/MainProxyPlan','mainProxyPlan');
const group = (name, now, all = [now], type = 'Selector') => ({name,now,all,type});
const groups = [group('GLOBAL','AI'),group('AI','出口'),group('Video','AI'),
  group('Maps','出口'),group('出口','A',['A','B']),group('直连','DIRECT')];
const nodes = {A:{type:'Vless'},B:{type:'Trojan'},DIRECT:{type:'Direct'}};

test('nested followers resolve through renamed main selector, ignoring GLOBAL and independent direct routes',()=>{
  const result = plan(groups,nodes,'rule','','AI');
  assert.equal(result.main,'出口');
  assert.equal(result.groups[0].name,'出口');
  assert.equal(result.routes.get('出口').followers,3);
  assert.equal(result.routes.get('Video').exit,'A');
  assert.equal(result.routes.get('Video').follows,true);
  assert.equal(result.routes.get('直连').canPin,false);
  assert.equal(result.routes.get('直连').exit,'DIRECT');
  assert.equal(result.routes.has('GLOBAL'),false);
});
test('pin changes presentation only, stale and ineligible pins fall back',()=>{
  const original=JSON.stringify(groups);
  const pinned=plan(groups,nodes,'rule','AI','');
  assert.equal(pinned.main,'AI');
  assert.equal(pinned.routes.get('AI').pinned,true);
  assert.equal(pinned.routes.get('AI').followers,1);
  for(const key of ['deleted','直连','GLOBAL','']) assert.equal(plan(groups,nodes,'rule',key,'').main,'出口');
  assert.equal(JSON.stringify(groups),original);
});
test('references and MATCH break ties, ambiguous selectors stay unranked',()=>{
  const choices = [group('Proxies','A'),group('Group','B')];
  assert.equal(plan(choices,nodes,'rule','','').main,'');
  assert.equal(plan(choices,nodes,'rule','','Group').main,'Group');
  assert.equal(plan([...choices,group('Example','A',['A','Group'])],nodes,'rule','','Proxies').main,'Group');
});
test('direct collapses groups and global retains only its active chain',()=>{
  assert.deepEqual(plan(groups,nodes,'direct','AI','').groups,[]);
  const global=plan(groups,nodes,'global','AI','');
  assert.deepEqual(global.groups.map(g=>g.name),['GLOBAL','AI','出口']);
  assert.equal(global.routes.get('GLOBAL').exit,'A');
});
test('cycles, missing nodes and balancing cannot invent a fixed exit',()=>{
  const broken=[group('x','y'),group('y','x'),group('z','missing'),group('pool','A',['A','B'],'LoadBalance')];
  const view=plan(broken,nodes,'rule','x','');
  assert.equal(view.main,'');
  for(const g of broken) assert.equal(view.routes.get(g.name).exit,'');
  assert.equal(view.routes.get('pool').dynamic,true);
});
test('changing a leaf refreshes collapsed follower rows without changing the direct row',()=>{
  const Data = load('viewmodel/HomeProxyListDataSource','HomeProxyListDataSource');
  const data = new Data();
  const view=structuredClone(groups);
  function refresh(){
    const result=plan(view,nodes,'rule','','');
    data.update(result.groups,nodes,new Set(),'',()=>assert.fail(),result.routes);
  }
  refresh();
  view[4].now='B';
  refresh();
  assert.equal(data.getData(5).route.exit,'B');
  assert.equal(data.getData(5).revision,1);
  assert.equal(data.getData(7).revision,0);
});
test('IPv4 endpoint rejects errors, non-address text, and invalid octets',()=>{
  const parse=load('service/ExitIp','parseExitIp');
  assert.equal(parse(' 203.0.113.8\n'),'203.0.113.8');
  for(const value of ['','01.2.3.4','1.2.3','256.0.1.1','<html>','::1','1.1.1.1 extra']) assert.throws(()=>parse(value));
});
test('IP requests skip cache, disallow redirects and release the handle on failure', async()=>{
  let count=0;
  const query=load('service/ExitIp','queryExitIp',{HttpProtocol:{HTTP1_1:0},RequestMethod:{GET:1},HttpDataType:{STRING:2},createHttp:()=>({
    async request(url, options){
      assert.equal(url,count ? 'https://checkip.amazonaws.com' : 'https://ipwho.is/?lang=zh-CN');
      assert.equal(options.usingCache,false);
      assert.equal(options.reuseConnections,false);
      assert.equal(options.header.Connection,'close');
      assert.equal(options.maxRedirects,0);
      return {responseCode:count ? 503 : 200,result:JSON.stringify({success:true,ip:'203.0.113.9'})};
    },
    destroy(){count++}
  })});
  assert.equal((await query()).ip,'203.0.113.9');
  await assert.rejects(query(true),/IP check failed/);
  assert.equal(count,2);
});
test('lookup uses the observed address and ISP, deduplicates region names, and handles missing metadata',()=>{
  const parse=load('service/ExitIp','parseExitInfo');
  const input={success:true,ip:'203.0.113.7',country:'新加坡',country_code:'SG',region:'新加坡',city:'新加坡'};
  assert.deepEqual(parse(JSON.stringify({...input,connection:{isp:'ISP',org:'org',asn:64500}})),
    {ip:input.ip,location:'新加坡',place:'新加坡',flag:'🇸🇬',isp:'ISP',asn:'AS64500'});
  assert.equal(parse(JSON.stringify({...input,connection:{org:'Network'}})).isp,'Network');
  assert.equal(parse(JSON.stringify(input)).isp,'');
  assert.throws(()=>parse(JSON.stringify({...input,success:false})));
  assert.throws(()=>parse('<html>'));
});
test('late IP responses cannot overwrite a more recent switch or a disconnect', async()=>{
  const pending=[];
  const Checker=load('service/ExitIp','ExitChecker',{HttpProtocol:{HTTP1_1:0},RequestMethod:{GET:1},HttpDataType:{STRING:2},createHttp:()=>({
    request:()=>new Promise(resolve=>pending.push(ip=>resolve({responseCode:200,result:JSON.stringify({success:true,ip})}))),
    destroy(){}
  })});
  const checker=new Checker();
  let current;
  checker.onChange=s=>{current=s};
  const first=checker.run(false,false);
  const second=checker.run(false,false);
  pending[1]('203.0.113.2');await second;
  pending[0]('203.0.113.1');await first;
  assert.equal(current.info.ip,'203.0.113.2');
  const third=checker.run(false,false);
  checker.reset();
  pending[2]('203.0.113.3');await third;
  assert.equal(current.info,undefined);
  assert.equal(current.busy,false);
});
test('manual mode clears the previous exit and waits for a tap before checking again', async()=>{
  let calls=0;
  const Checker=load('service/ExitIp','ExitChecker',{HttpProtocol:{HTTP1_1:0},RequestMethod:{GET:1},HttpDataType:{STRING:2},createHttp:()=>({
    async request(){
      const ip='203.0.113.' + (++calls);
      return {responseCode:200,result:JSON.stringify({success:true,ip})};
    },
    destroy(){}
  })});
  const checker=new Checker();
  let state;
  checker.onChange=value=>{state=value};
  await checker.run(false,false);
  assert.equal(state.info.ip,'203.0.113.1');
  checker.onNodeChanged(false,false);
  assert.equal(state.info,undefined);
  assert.equal(state.busy,false);
  await new Promise(resolve=>setTimeout(resolve,550));
  assert.equal(calls,1);
  await checker.run(false,false);
  assert.equal(state.info.ip,'203.0.113.2');
});
test('rapid selections issue one lookup and a cancelled scheduled check never starts',async()=>{
  const urls=[];
  const Checker=load('service/ExitIp','ExitChecker',{HttpProtocol:{HTTP1_1:0},RequestMethod:{GET:1},HttpDataType:{STRING:2},createHttp:()=>({
    async request(url){ urls.push(url); return {responseCode:200,result:JSON.stringify({success:true,ip:'203.0.113.10'})}; },
    destroy(){}
  })});
  const checker=new Checker();
  checker.onNodeChanged(true, false);
  checker.onNodeChanged(true, true);
  const cancelled=new Checker();
  cancelled.onNodeChanged(true, false);
  cancelled.onNodeChanged(false, false);
  await new Promise(resolve=>setTimeout(resolve,550));
  assert.deepEqual(urls,['https://ipwho.is/?lang=en']);
});
test('notification uses separate upload and download rates and handles invalid samples',()=>{
  const rate=load('service/BackgroundKeeper','noticeRate');
  assert.equal(rate(0),'0 B/s');
  assert.equal(rate(1536),'1.5 KB/s');
  assert.equal(rate(1048576),'1.0 MB/s');
  assert.equal(rate(NaN),'—');
});

test('compact place omits administrative districts, details keep the whole location',()=>{
  const parse=load('service/ExitIp','parseExitInfo');
  const input={success:true,ip:'203.0.113.7',country:'日本',country_code:'jp',region:'東京都',city:'东京'};
  const result=parse(JSON.stringify(input));
  assert.equal(result.place,'日本 · 东京');
  assert.equal(result.location,'日本 · 東京都 · 东京');
  assert.equal(result.flag,'🇯🇵');
  const unknown=parse(JSON.stringify({...input,country_code:'-',city:'日本'}));
  assert.equal(unknown.flag,'🌐');
  assert.equal(unknown.place,'日本');
  const tw=parse(JSON.stringify({...input,country:'Taiwan',country_code:'TW',region:'Taipei',city:'Taipei'}));
  assert.equal(tw.flag,'🇨🇳');
});
