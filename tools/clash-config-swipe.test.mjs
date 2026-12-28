// 配置滑动/置顶行为：真实排序、仓库写入、页面动作和备份恢复；不操作设备。
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import test from 'node:test';
const read=name=>readFileSync(new URL('../entry/src/main/ets/'+name,import.meta.url),'utf8');
const strip=s=>stripTypeScriptTypes(s.replace(/^import[\s\S]*?;\n/gm,'').replace(/\bexport /g,''));
const I18n={t:k=>k};const ProfileType={Remote:'remote',Local:'local'};
const {sortProfilesForPresentation,subscriptionRowKey}=new Function(strip(read('service/SubscriptionPresentation.ets'))+';return {sortProfilesForPresentation,subscriptionRowKey}')();
const {ProfileOperationQueue}=new Function(strip(read('service/SubscriptionPolicy.ets'))+';return {ProfileOperationQueue}')();
const {validBackupProfile}=new Function(strip(read('service/BackupFormat.ts'))+';return {validBackupProfile}')();
function method(source,begin,end,bindings={}){
 const start=source.indexOf(begin);assert.ok(start>=0,begin);const until=source.indexOf(end,start);assert.ok(until>start,end);
 const body=source.slice(start,until).trim().replace(/^private /,'').replace(/^async (\w+)\(/,'async function $1(');
 return new Function(...Object.keys(bindings),'return '+stripTypeScriptTypes(body))(...Object.values(bindings));
}
test('pin sort is stable, independent of current, and does not mutate source order',()=>{
 const profiles=[{uid:'a'},{uid:'current'},{uid:'b',pinnedAt:10},{uid:'c',pinnedAt:20},{uid:'d'}];
 assert.deepEqual(sortProfilesForPresentation(profiles,'current').map(x=>x.uid),['c','b','a','current','d']);
 assert.deepEqual(sortProfilesForPresentation(profiles,'d').map(x=>x.uid),['c','b','a','current','d']);
 assert.deepEqual(profiles.map(x=>x.uid),['a','current','b','c','d']);
 assert.notEqual(subscriptionRowKey(profiles[0]),subscriptionRowKey({...profiles[0],pinnedAt:1}));
});
const repoSource=read('service/ProfileRepository.ets');
const pin=method(repoSource,'  async setPinned(','  async setProxySelection(',{profileQueue:new ProfileOperationQueue(),isProfileRestoreInProgress:()=>false,I18n});
test('pin persists only ordering metadata; unpin leaves content, current and check dates intact',async()=>{
 let saved={current:'a',profiles:[{uid:'a',updated:123,lastCheckAt:456},{uid:'b',pinnedAt:100}]};
 const vm={withMutation:async f=>f(),listInternal:async()=>structuredClone(saved),saveIndex:async v=>{saved=structuredClone(v)}};
 await pin.call(vm,'a',true);assert.ok(saved.profiles[0].pinnedAt>100);assert.equal(saved.current,'a');
 assert.equal(saved.profiles[0].updated,123);assert.equal(saved.profiles[0].lastCheckAt,456);
 await pin.call(vm,'a',false);assert.equal(saved.profiles[0].pinnedAt,0);assert.equal(saved.current,'a');
});
test('failed pin persistence leaves confirmed state unchanged and rejects missing profile',async()=>{
 const saved={current:'a',profiles:[{uid:'a'}]};const vm={withMutation:async f=>f(),listInternal:async()=>structuredClone(saved),saveIndex:async()=>{throw Error('disk')}};
 await assert.rejects(pin.call(vm,'a',true),/disk/);assert.equal(saved.profiles[0].pinnedAt,undefined);
 await assert.rejects(pin.call(vm,'missing',true),/profile_repo_not_found/);
});
const page=read('pages/ConfigurationPage.ets');
const toggle=method(page,'  async toggleProfilePin(','  private async profileSwipeAction(',{I18n});
test('repeated pin taps use persisted latest state and wait for native collapse before sorting',async()=>{
 let current={uid:'a'};const actions=[];const vm={pinChanging:false,collapseProfileSwipe:async()=>actions.push('collapse'),getRepository:()=>({list:async()=>({profiles:[{...current}]}),setPinned:async(_,enabled)=>{actions.push(enabled?'pin':'unpin');current.pinnedAt=enabled?100:0}}),refresh:async()=>actions.push('refresh'),toast:assert.fail};
 await toggle.call(vm,{uid:'a'});await toggle.call(vm,{uid:'a'});
 assert.deepEqual(actions,['collapse','pin','refresh','collapse','unpin','refresh']);assert.equal(current.pinnedAt,0);
});
const swipe=method(page,'  private async profileSwipeAction(','  private profileSwipeOptions(',{I18n,ProfileType});
test('left actions use existing detail/update/delete paths; local update explains incompatibility',async()=>{
 const events=[];const remote={uid:'a',type:'remote'},local={uid:'l',type:'local'};
 const vm={swipeBusy:false,profiles:[remote,local],collapseProfileSwipe:async()=>events.push('collapse'),openProfile:p=>events.push('edit:'+p.uid),updateProfile:async p=>events.push('update:'+p.uid),deleteProfile:async p=>events.push('delete:'+p.uid),toast:m=>events.push(m)};
 await swipe.call(vm,remote,'edit');await swipe.call(vm,remote,'update');await swipe.call(vm,remote,'delete');await swipe.call(vm,local,'update');
 assert.deepEqual(events,['collapse','edit:a','collapse','update:a','collapse','delete:a','collapse','profile_repo_local_no_update']);
 assert.equal(vm.swipeBusy,false);
 const options=page.slice(page.indexOf('  private profileSwipeOptions('),page.indexOf('  @Builder\n  private ProfileSwipeButton('));
 assert.match(options,/SwipeEdgeEffect.Spring/);assert.doesNotMatch(options,/onAction/);
 const card=page.slice(page.indexOf('  ProfileCard('));
 assert.doesNotMatch(card,/config_update|config_delete|openProfile\(p\)/);assert.doesNotMatch(card,/Button\(\$r\('app\.string\.config_enable'\)\)/);assert.match(card,/useProfile\(p\.uid\)/);
});
test('delete still requires explicit confirmation and cancellation does not persist',async()=>{
 const remove=method(page,'  async deleteProfile(','  openProfile(',{I18n});let deleted=0;
 const vm={recoveringUid:'',hasRescue:()=>false,confirm:async()=>false,getRepository:()=>({delete:async()=>deleted++})};
 await remove.call(vm,{uid:'a'});assert.equal(deleted,0);
});
test('old backups without pin remain valid; invalid pin types are rejected',()=>{
 const old={uid:'a',name:'A',type:'local'};assert.equal(validBackupProfile(old),true);
 assert.equal(validBackupProfile({...old,pinnedAt:123}),true);
 for(const pinnedAt of ['123',NaN,-1,Infinity,8640000000000001])assert.equal(validBackupProfile({...old,pinnedAt}),false);
});
test('actual restore preserves pin order and current selection with fresh imported IDs',async()=>{
 const restore=method(repoSource,'  async restoreFromBackup(','  private async setCurrentInternal(',{profileQueue:new ProfileOperationQueue(),isProfileRestoreInProgress:()=>true,validBackupProfile,I18n,ProfileType,MAX_CONFIG_SIZE:10*1024*1024,util:{TextEncoder:class{encodeInto(v){return new TextEncoder().encode(v)}}}});
 let saved,id=0;const vm={profilesDir:'/fixture',listInternal:async()=>({current:'existing',profiles:[{uid:'existing'}]}),normalizeSubscription:s=>s,newUid:()=>`new${++id}`,writeText:async()=>{},writeProfileContent:async()=>{},saveIndex:async s=>{saved=s},removeQuietly:async()=>{}};
 await restore.call(vm,{current:'old',entries:[{profile:{uid:'old',name:'A',type:'local',pinnedAt:77},content:'fixture'}]},false);
 assert.equal(saved.current,'existing');assert.equal(saved.profiles[1].pinnedAt,77);assert.equal(saved.profiles[1].uid,'new1');assert.equal(saved.profiles[1].autoUpdate,false);
});

test('maximum valid imported pin never makes later pin invalid for backup/export',async()=>{
 let saved={current:'a',profiles:[{uid:'a',name:'A',type:'local'},{uid:'b',name:'B',type:'local',pinnedAt:8640000000000000}]};
 const vm={withMutation:async f=>f(),listInternal:async()=>structuredClone(saved),saveIndex:async s=>{saved=structuredClone(s)}};
 await pin.call(vm,'a',true);
 assert.ok(saved.profiles[0].pinnedAt>saved.profiles[1].pinnedAt);
 assert.deepEqual(sortProfilesForPresentation(saved.profiles,'a').map(p=>p.uid),['a','b']);
 for(const p of saved.profiles)assert.equal(validBackupProfile(p),true);
 await pin.call(vm,'b',false);assert.equal(saved.profiles[1].pinnedAt,0);
});
test('pin controls are native swipe actions, labels are outside fixed circles, material is capability guarded',()=>{
 assert.match(page,/\.swipeAction\(this.profileSwipeOptions\(p\)\)/);
 assert.match(page,/\.width\(44\).height\(44\).type\(ButtonType.Circle\)/);
 assert.match(page,/\.systemMaterial\(profileSwipeMaterial\(danger\)\)/);
 const material=page.slice(page.indexOf('function profileSwipeMaterial'),page.indexOf('@Component'));
 assert.match(material,/if \(danger\) return undefined/);assert.match(material,/deviceInfo\.apiAvailable\('26\.0\.0'\)/);
 assert.match(page,/if \(deviceInfo\.apiAvailable\('26\.0\.0'\)\) \{[\s\S]{0,600}\.systemMaterial\(profileSwipeMaterial\(danger\)\)/);
 assert.match(material,/isImmersiveMaterialSupported/);assert.match(material,/interactive: true/);
});

test('tap selects only a non-current non-rescue profile, not a separate enable button', async () => {
 const select=method(page,'  async useProfile(','  /**\n   * 启用/切换配置',{I18n});
 const chosen=[], notices=[];
 const vm={currentUid:'a',recoveringUid:'',hasRescue:uid=>uid==='rescue',toast:m=>notices.push(m),
   activateProfile:async uid=>{chosen.push(uid);vm.currentUid=uid;}};
 await select.call(vm,'a');await select.call(vm,'b');await select.call(vm,'b');await select.call(vm,'rescue');await select.call(vm,'a');
 assert.deepEqual(chosen,['b','a']);assert.deepEqual(notices,['subscription_rescue_hint']);
 const card=page.slice(page.indexOf('  ProfileCard('));
 assert.match(card,/onClick\(\(\) => \{ void this\.useProfile\(p\.uid\); \}\)/);
 assert.ok(card.indexOf('useProfile(p.uid)')<card.indexOf('this.toggleAutomatic(p)'));
 assert.match(card,/border\(\{ width: 1, color: p\.uid === this\.currentUid/);
});
