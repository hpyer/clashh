// 使用合成数据运行实际节点解析与卡片绑定/渲染投影；不依赖系统桌面进程。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
const read = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8');
const strip = source => stripTypeScriptTypes(source.replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport /g, ''));
const card = read('widget/pages/ClashCard.ets');
const { parseNodeView } = new Function(strip(read('service/CardNodeView.ets')) + ';return {parseNodeView};')();
const { initialSnapshot, buildBindingData } = new Function('formBindingData',
  strip(read('service/CardStateStore.ets')) + ';return {initialSnapshot,buildBindingData};')({createFormBindingData: data=>data});
const fixture = (current = 'Node B', delay = 80) => ({
  proxies:{
    Select:{name:'Select',type:'Selector',now:current,all:['Node A','Node B','Node C']},
    'Node A':{name:'Node A',type:'Vless',history:[{time:0,delay:130}]},
    'Node B':{name:'Node B',type:'Vless',history:[{time:0,delay}]},
    'Node C':{name:'Node C',type:'Vless',history:[]}
  }
});
test('only the native 1*2 dimension is advertised and all old instances receive wide binding', () => {
 const config=JSON.parse(readFileSync(new URL('../entry/src/main/resources/base/profile/form_config.json',import.meta.url),'utf8'));
 assert.deepEqual(config.forms[0].supportDimensions,['1*2']);
 assert.equal(config.forms[0].defaultDimension,'1*2');
 const old=buildBindingData(initialSnapshot('legacy','2*2',''));
 assert.equal(old.dimension,'1*2');
 assert.doesNotMatch(card,/LargeCardLayout|LargeContent|TestDelayButton|visibleNodes/);
});
test('wide card receives current true node after initial binding or profile change',()=>{
 const initial=initialSnapshot('wide','1*2','');
 assert.equal(buildBindingData(initial).nodeName,'--');
 assert.equal(buildBindingData(initial).checking,true);
 for(const name of ['Node B','Node A','Node B']) {
  const view=parseNodeView(JSON.stringify(fixture(name)),1);
  const data=buildBindingData({...initial,checking:false,nodeName:view.current,profileName:'Fixture'});
  assert.equal(data.nodeName,name);
  assert.equal(data.profileName,'Fixture');
  assert.ok(!('nodeName1' in data) && !('delayBusy' in data));
 }
});
test('wide card keeps connection, empty-config and open-app actions',()=>{
 assert.match(card,/this.WideCardLayout\(\)/);
 assert.match(card,/this.WideContent\(\)/);
 assert.match(card,/this.RocketMark\(34, 14, 0\)/);
 assert.match(card,/method: 'toggleVpnFromCard'/);
 assert.match(card,/action: 'router'/);
 assert.match(card,/card_no_profile_hint/);
});
test('desktop card dedicated batch testing is removed; app latency regression remains',()=>{
 const entry=read('entryability/EntryAbility.ets');
 const store=read('service/CardStateStore.ets');
 assert.doesNotMatch(entry+store+card,/testCardDelays|CARD_DELAY_METHOD|delayBusy/);
});
test('current remains counted when group membership excludes it', () => {
  const raw={proxies:{GLOBAL:{name:'GLOBAL',type:'Selector',now:'Directly selected',all:[]},'Directly selected':{name:'Directly selected',type:'Vless',history:[]}}};
  const view=parseNodeView(JSON.stringify(raw),3);
  assert.equal(view.current,'Directly selected');
  assert.equal(view.total,1);
  assert.equal(view.nodes.length,1);
});

function cardSyncFixture() {
  let current='old';
  let queryCount=0;
  let resumeQuery;
  let entered;
  const enteredQuery=new Promise(resolve=>{entered=resolve});
  const releaseQuery=new Promise(resolve=>{resumeQuery=resolve});
  const updates=[];
  const forms=[{formId:'wide',dimension:2},{formId:'square',dimension:3}];
  const client={getState:()=>1,request:async()=>{
    const captured=current;
    if(++queryCount===1){entered();await releaseQuery;}
    return JSON.stringify({proxies:{Selector:{name:'Selector',type:'Selector',now:captured+'-node',all:[captured+'-node']},
      [captured+'-node']:{name:captured+'-node',type:'Vless',history:[]}}});
  }};
  const dependencies={
    formBindingData:{createFormBindingData:v=>v},formInfo:{FormDimension:{Dimension_2_2:3}},
    formProvider:{getPublishedRunningFormInfos:async()=>forms,updateForm:async(id,data)=>updates.push({id,...data})},
    ProfileRepository:class {async list(){return {current,profiles:[{uid:'old',name:'Old'},{uid:'new',name:'New'}]};}},
    VpnSessionStore:class {async read(){return {desired:true};}},
    CardInverseColorStore:class {async read(){return '';}},
    isOwnVpnActive:async()=>true,resolveCardVpnFlags:()=>({connected:true,checking:false,dropped:false}),
    ClashClient:{getInstance:()=>client},ClashClientState:{Connected:1},RpcMethod:{QueryProxyGroup:0},
    parseNodeView,hilog:{warn:()=>{}}
  };
  const actual=new Function(...Object.keys(dependencies),strip(read('service/CardStateStore.ets'))+
    ';return {refreshAllForms,pushToForm,enqueueCardRefresh};')(...Object.values(dependencies));
  return {actual,updates,enteredQuery,change:()=>{current='new'},resumeQuery,queries:()=>queryCount};
}

test('a slow card refresh begun on old configuration rereads new configuration before publishing',async()=>{
  const f=cardSyncFixture();
  const first=f.actual.refreshAllForms({});
  await f.enteredQuery;
  f.change();
  const second=f.actual.refreshAllForms({});
  // A later refresh cannot race ahead of an earlier RPC.
  assert.equal(f.updates.length,0);
  f.resumeQuery();
  await Promise.all([first,second]);
  assert.equal(f.queries(),3);
  assert.equal(f.updates.length,4);
  for(const record of f.updates) {
    assert.equal(record.profileName,'New');
    assert.equal(record.nodeName,'new-node');
    assert.ok(!('nodeName1' in record));
  }
  assert.deepEqual(f.updates.map(x=>x.dimension),['1*2','1*2','1*2','1*2']);
});

test('single-form and all-form refreshes share FIFO; failure does not poison later refresh',async()=>{
  const f=cardSyncFixture();
  const order=[];
  const a=f.actual.enqueueCardRefresh(async()=>{order.push('first');throw Error('test failure')});
  const b=f.actual.enqueueCardRefresh(async()=>order.push('second'));
  await assert.rejects(a,/test failure/);
  await b;
  assert.deepEqual(order,['first','second']);
});

test('card recursively flattens nested selector, failover and URL-test groups into real nodes',()=>{
 const proxies={
  GLOBAL:{name:'GLOBAL',type:'Selector',now:'Airport',all:['Airport','DIRECT']},
  Airport:{name:'Airport',type:'Selector',now:'Failover',all:['Auto','Failover','A','DIRECT']},
  Auto:{name:'Auto',type:'URLTest',now:'A',all:['A','B']},
  Failover:{name:'Failover',type:'Fallback',now:'B',all:['B','C','Auto']},
  A:{name:'A',type:'Vless',history:[{delay:100}]},
  B:{name:'B',type:'Vless',history:[{delay:2155}]},
  C:{name:'C',type:'Vless',history:[]},
  DIRECT:{name:'DIRECT',type:'Direct'}
 };
 for(const mode of ['rule','global']) {
  const view=parseNodeView(JSON.stringify({proxies,mode}),3);
  assert.equal(view.current,'B');
  assert.deepEqual(view.nodes.map(n=>n.name),['B','A','C']);
  assert.equal(view.nodes[0].delay,2155);
  assert.equal(view.nodes[0].current,true);
  assert.equal(view.total,3);
 }
 const direct=parseNodeView(JSON.stringify({proxies,mode:'direct'}),3);
 assert.equal(direct.current,'DIRECT');
 assert.ok(direct.nodes.every(n=>!n.current && n.name!=='DIRECT'));
});
test('unresolved names and group cycles cannot appear as real nodes',()=>{
 const view=parseNodeView(JSON.stringify({proxies:{
  A:{name:'A',type:'Selector',now:'B',all:['B','Missing']},
  B:{name:'B',type:'URLTest',now:'A',all:['A']}
 }}),3);
 assert.equal(view.current,'--');
 assert.deepEqual(view.nodes,[]);
});

const {resolveDelayDisplay}=new Function(strip(read('viewmodel/ProxyViewModel.ets'))+';return {resolveDelayDisplay};')();
const home=read('components/HomeProxySection.ets');
const color=home.slice(home.indexOf('  delayColor(row:'),home.lastIndexOf('\n}'));
const HomeDelayColor=new Function('$r','DELAY_GOOD_MS','DELAY_FAIR_MS',
 stripTypeScriptTypes('class HomeDelayColor {\n'+color+'}')+'\nreturn HomeDelayColor;')(s=>s,280,660);
test('card-made mihomo RFC3339 history displays fresh latency in app with threshold color',()=>{
 const now=Date.parse('2026-12-18T11:48:00Z');
 const recent='2026-12-18T11:47:59.123456789Z';
 for(const [value,expected] of [[100,'success'],[450,'warning'],[2155,'error']]){
  const display=resolveDelayDisplay({testing:false,historyDelay:value,historyTime:recent,now});
  assert.deepEqual(display,{state:'fresh',value});
  assert.equal(new HomeDelayColor().delayColor({delayState:display.state,delay:display.value}),'app.color.'+expected);
 }
 assert.equal(resolveDelayDisplay({testing:false,historyDelay:150,historyTime:'2026-12-18T11:40:00Z',now}).state,'stale');
 assert.equal(resolveDelayDisplay({testing:false,historyDelay:150,historyTime:'unknown',now}).state,'stale');
});
test('a later card history result wins over older app result; latest app measurement remains unchanged',()=>{
 const now=Date.parse('2026-12-18T11:48:00Z');
 const input={testing:false,localDelay:120,localAt:now-10000,historyDelay:2155,historyTime:'2026-12-18T11:47:59Z',now};
 assert.deepEqual(resolveDelayDisplay(input),{state:'fresh',value:2155});
 assert.deepEqual(resolveDelayDisplay({...input,localAt:now}),{state:'fresh',value:120});
 assert.deepEqual(resolveDelayDisplay({...input,testing:true}),{state:'testing',value:-1});
});
test('card never attributes bare-name history to an ambiguous supplier node',()=>{
 const raw={mode:'rule',ambiguousProxyNames:['shared'],proxies:{
  GroupA:{name:'GroupA',type:'Selector',now:'shared',all:['shared','single']},
  shared:{name:'shared',type:'Socks5',history:[{time:0,delay:123}]},
  single:{name:'single',type:'Socks5',history:[{time:0,delay:42}]}
 }};
 const nodes=parseNodeView(JSON.stringify(raw),3).nodes;
 assert.equal(nodes.find(n=>n.name==='shared').delay,-1);
 assert.equal(nodes.find(n=>n.name==='single').delay,42);
});
