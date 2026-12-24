// 只使用 .invalid 与合成节点，验证真实订阅下载/解析入口，不读取个人订阅或二维码。
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import test from 'node:test';
const read = name => readFileSync(new URL('../entry/src/main/ets/'+name,import.meta.url),'utf8');
const strip = s=>stripTypeScriptTypes(s.replace(/^import[\s\S]*?;\n/gm,'').replace(/^@Concurrent\s*$/gm, '').replace(/\bexport /g,''));
const run=(file,names,bindings={})=>new Function(...Object.keys(bindings),strip(read(file))+';return {'+names.join(',')+'};')(...Object.values(bindings));
const I18n={t:(key,...args)=>key==='share_generated_comment'?'# Synthetic fixture':key==='share_group_name'?'Fixture':key+args.join(',')};
const util={TextDecoder:{create:()=>({decodeToString:value=>new TextDecoder().decode(value)})}};
// 此批专测节点链接转 YAML 和响应分类；JSON 是 YAML 子集，格式验证边界在测试中只接收 JSON。
// 不依赖本机 oh_modules，保持 CI 可复现；真实 YAML 库/内核加载由 ArkTS 构建与设备验收覆盖。
const parseYaml=JSON.parse;
const input=run('service/ProfileInput.ets',['inspectSubscriptionUrl','inspectConfigContent','inspectConfigContentAsync','subscriptionResponseIssue','checkDownloadSize','parseContentLength'],{I18n,parseYaml,taskpool:{execute:async(fn,...args)=>fn(...args)}});
const model=run('service/ShareLinkModel.ets',['shareGroupName','JsonNode','NameRegistry','SHARE_SCHEMES','decodeBase64Text','isTruthy','parseQuery','parseShareLink','quote','safeDecode','splitAlpn','toPort'],{I18n,util});
const parser=run('service/ShareLinkParser.ets',['convertShareLinks','isShareLinkPayload'],{I18n,...model});
const {ProfileOperationQueue,parseSubscriptionQuota}=run('service/SubscriptionPolicy.ets',['ProfileOperationQueue','parseSubscriptionQuota']);
const link='vless://00000000-0000-0000-0000-000000000001@fixture.invalid:443?encryption=none&security=reality&sni=example.invalid&fp=chrome&pbk=fixture-public-key&sid=1234&type=tcp&flow=xtls-rprx-vision#Fixture';
function fixture(response,status=200,networkError){
 const events=new Map();let saved;
 const http={RequestMethod:{GET:'GET'},createHttp:()=>({on:(n,f)=>events.set(n,f),destroy:()=>{},requestInStream:async()=>{
  if(networkError) throw networkError;
  events.get('headersReceive')?.({'subscription-userinfo':'upload=0;download=0;total=1024;expire=2000000000'});
  const bytes=new TextEncoder().encode(response);events.get('dataReceive')?.(bytes.buffer);return status;
 }})};
 const {ProfileRepository}=run('service/ProfileRepository.ets',['ProfileRepository'],{I18n,util,http,ProfileOperationQueue,parseSubscriptionQuota,...input,...parser,ProfileType:{Remote:'remote'},sanitizeLogPayload:()=> 'safe network failure'});
 const repo=new ProfileRepository({filesDir:'/fixture'});repo.newUid=()=> 'fixture';repo.saveNewProfile=async(p,yaml)=>{saved={p,yaml};};
 return {repo,saved:()=>saved};
}
for(const [name,payload] of [['plain',link+'\r\n'+link.replace('#Fixture','#Second')],['base64',Buffer.from(link).toString('base64')],['base64url',Buffer.from(link).toString('base64url')],['wrapped-base64',Buffer.from(link).toString('base64').match(/.{1,40}/g).join('\n')]]){
 test('Standard '+name+' VLESS REALITY subscription imports through actual repository download',async()=>{
  const f=fixture(payload);const p=await f.repo.importFromUrlInternal('https://fixture.invalid/sub/synthetic');
  assert.equal(p.type,'remote');assert.equal(p.url,'https://fixture.invalid/sub/synthetic');assert.equal(p.extra.total,1024);
  const proxies=f.saved().yaml.split('proxy-groups:')[0].split('\n').filter(line=>line.startsWith('  - {')).map(line=>JSON.parse(line.slice(4)));
  assert.equal(proxies.length,name==='plain'?2:1);
  assert.equal(proxies[0].type,'vless');assert.equal(proxies[0]['reality-opts']['public-key'],'fixture-public-key');
 });
}
test('HTML or Xray JSON gives actionable content error without recording body',async()=>{
 for(const [body,key] of [['<!DOCTYPE html><html><body>private-token</body></html>','profile_response_html'],[JSON.stringify({outbounds:[{protocol:'vless',settings:{secret:'private-token'}}]}),'profile_response_xray']]){
  const f=fixture(body);await assert.rejects(f.repo.importFromUrlInternal('https://fixture.invalid/sub/synthetic'),e=>e.message===key&&!e.message.includes('private-token'));assert.equal(f.saved(),undefined);
 }
});
test('valid Clash JSON is not confused with Xray JSON',()=>{
 const content=JSON.stringify({proxies:[{name:'fixture',type:'direct'}],outbounds:[]});
 assert.equal(input.subscriptionResponseIssue(content),'');assert.equal(input.inspectConfigContent(content).valid,true);
});
test('unsupported node within Standard list refuses partial config and keeps detail',async()=>{
 const f=fixture(link+'\nunsupported://private-token');
 await assert.rejects(f.repo.importFromUrlInternal('https://fixture.invalid/sub/synthetic'),e=>e.errors?.length===1&&e.errors[0].line===2&&!e.message.includes('private-token'));
 assert.equal(f.saved(),undefined);
});
test('HTTP status failures do not guess the QR is not a VPN node and do not persist',async()=>{
 const f=fixture('',404);await assert.rejects(f.repo.importFromUrlInternal('https://fixture.invalid/sub/synthetic'),/profile_repo_download_failed/);assert.equal(f.saved(),undefined);
});
test('automatic-check control retains accessibility description and omits empty quota or check rows',()=>{
 const page=read('pages/ConfigurationPage.ets');
 assert.match(page,/accessibilityDescription\(\$r\('app\.string\.subscription_auto_hint'\)\)/);
 assert.match(page,/p\.type === ProfileType\.Remote && p\.extra !== undefined/);
 assert.match(page,/p\.type === ProfileType\.Remote && \(p\.lastCheckAt \?\? 0\) > 0/);
});

test('successful deletion notifies homepage only after persistence, failure does not publish',async()=>{
 const page=read('pages/ConfigurationPage.ets');const body=page.slice(page.indexOf('  async deleteProfile('),page.indexOf('  openProfile(')).trim().replace('async deleteProfile(', 'async function deleteProfile(');
 const remove=new Function('I18n', 'return '+stripTypeScriptTypes(body))(I18n);
 for(const fail of [false,true]){
  const events=[];const vm={recoveringUid:'',hasRescue:()=>false,currentUid:'other',profileChangeEpoch:4,confirm:async()=>true,
   getRepository:()=>({delete:async()=>{events.push('persist');if(fail)throw Error('disk');}}),refresh:async()=>events.push('refresh'),toast:()=>{}};
  await remove.call(vm,{uid:'synthetic',name:'Fixture'});
  assert.equal(vm.profileChangeEpoch,fail?4:5);assert.deepEqual(events,fail?['persist']:['persist','refresh']);
 }
});

test('subscription transport timeout is distinguished from format errors',async()=>{
 const f=fixture('',200,new Error('Operation timeout: https://fixture.invalid/private-token'));
 await assert.rejects(f.repo.importFromUrlInternal('https://fixture.invalid/sub/synthetic'),e=>e.message==='profile_repo_download_timeout'&&!e.message.includes('private-token'));
 assert.equal(f.saved(),undefined);
});
test('link import provides visible busy feedback for subscription and local processing',()=>{
 const page=read('pages/ConfigurationPage.ets');
 assert.match(page,/if \(this.loading\) \{[\s\S]*?LoadingProgress\(\)[\s\S]*?config_downloading[\s\S]*?config_importing/);
 assert.match(page,/finally \{\s*this.loading = false;/);
});

test('subscription progress indicator and label are horizontally centered together',()=>{
 const page=read('pages/ConfigurationPage.ets');
 const row=page.slice(page.indexOf('if (this.loading) {',page.indexOf('private ProfileRoot')),page.indexOf('if (this.profiles.length > 0)',page.indexOf('private ProfileRoot')));
 assert.match(row,/LoadingProgress\(\)/);
 assert.match(row,/justifyContent\(FlexAlign.Center\)/);
});
