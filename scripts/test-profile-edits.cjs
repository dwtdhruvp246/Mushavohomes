// Synthetic settings forms, notification timers and delayed requests. No hosted writes.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');
const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m=>m[1]).find(s=>s.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');

function fixture(role='tenant') {
  const writes = [], timers = [];
  const db = {
    rpc(name) { assert.equal(name,'tenant_landlord_relationships'); return {data:[]}; },
    from(table) { assert.equal(table,'profiles'); return this; },
    update(fields) { writes.push({...fields}); return this; },
    eq(key,id) { assert.deepEqual([key,id],['id','one']); return this; },
    select() { return this; },
    single() { return {data:{id:'one',...writes.at(-1)}}; }
  };
  const window = {supabase:{createClient:()=>db},clearTimeout(){},setTimeout(fn){timers.push(fn);},
    MushavoSessionSecurity:{expiredResponse:()=>false}};
  const app = client.runInNewContext({window});
  Object.assign(app,{
    currentShell:role==='tenant'?'tenant':'app', currentPage:role==='tenant'?'tenant-settings':'settings',
    profile:{id:'one',role,full_name:'Original',phone:'100',email:'one@example.invalid'},user:{id:'one'},
    loadUnreadCount:async()=>{},confirmRecentSignIn:async()=>true
  });
  app.loadSettingsData();
  return {app,db,timers,writes,form:app.settings.profileForm};
}

test('a notification refresh updates tenant relationships without resetting the name or a cleared phone',async()=>{
  const {app,db,timers,writes} = fixture();
  Object.assign(app.settings.profileForm,{fullName:'Draft name',phone:''});
  db.rpc = () => ({data:[{tenant_id:'new-link'}]});
  app.handleRealtimeChange({table:'notifications'});
  for (const fn of timers) await fn();
  assert.equal(app.settings.tenantLandlords[0].tenant_id,'new-link');
  assert.equal(app.settings.profileForm.fullName,'Draft name');
  assert.equal(app.settings.profileForm.phone,'');
  assert.deepEqual(writes,[]);
});

for (const role of ['tenant','landlord','staff','management_staff','management_leader']) {
  test(role+' keeps changed fields only, then cancels to the latest server profile',async()=>{
    const {app,form,writes} = fixture(role);
    form.fullName = 'Local edit';
    Object.assign(app.profile,{full_name:'New server name',phone:'200',email:'new@example.invalid'});
    await app.refreshCurrentPagePreservingView();
    assert.deepEqual({...app.settings.profileForm},{fullName:'Local edit',phone:'200',email:'new@example.invalid'});
    app.cancelProfileChanges();
    assert.equal(app.settings.profileForm.fullName,'New server name');
    assert.equal(app.profileHasChanges(),false);
    await app.saveProfileSettings();
    assert.deepEqual(writes,[]);
  });
}

test('a denied check or network failure preserves edits for retry and saves only the cleared phone',async()=>{
  const {app,db,form,writes} = fixture();
  form.phone = '';
  app.confirmRecentSignIn = async()=>false;
  await app.saveProfileSettings();
  assert.deepEqual(writes,[]);
  app.confirmRecentSignIn = async()=>true;
  const success = db.single;
  db.single = async()=>{throw Error('Disconnected');};
  await app.saveProfileSettings();
  assert.ok(app.settings.error);
  assert.equal(app.settings.savingProfile,false);
  app.loadSettingsData();
  assert.equal(app.settings.profileForm.phone,'');
  db.single = success;
  await app.saveProfileSettings();
  assert.deepEqual(writes,[{phone:null},{phone:null}]);
  assert.equal(app.profile.phone,null);
  assert.equal(app.profileHasChanges(),false);
  assert.equal(app.settings.message,'Profile updated.');
});

test('an earlier profile read cannot undo a save, and typing during the save starts another draft',async()=>{
  const {app,form,db,writes} = fixture();
  const read = Promise.withResolvers(), write = Promise.withResolvers();
  db.maybeSingle = ()=>read.promise;
  db.single = ()=>write.promise;
  const before = {...app.profile,phone:'200'};
  const refresh = app.refreshAccountContextFromRealtime();
  form.fullName = 'First';
  const save = app.saveProfileSettings();
  await app.saveProfileSettings();
  form.fullName = 'Second';
  write.resolve({data:{id:'one',full_name:'First'}});
  await save;
  assert.deepEqual(writes,[{full_name:'First'}]);
  read.resolve({data:before});
  assert.equal(await refresh,true);
  await app.refreshCurrentPage();
  assert.equal(app.profile.full_name,'First');
  assert.equal(app.settings.profileForm.phone,'200');
  assert.equal(app.settings.profileForm.fullName,'Second');
  assert.equal(app.settings.message,'');
  assert.equal(app.profileHasChanges(),true);
});

for (const change of [{id:'two'},{role:'landlord'}]) {
  test('a change of '+Object.keys(change)[0]+' clears private drafts and ignores late tenant and save results',async()=>{
    const {app,form,db,writes} = fixture();
    const write = Promise.withResolvers(), read = Promise.withResolvers(), started = Promise.withResolvers();
    db.single = ()=>{started.resolve(); return write.promise;};
    db.rpc = ()=>read.promise;
    const links = app.loadTenantSettingsLandlords();
    form.fullName = 'Private edit';
    app.settings.passwordForm.password = 'private';
    const save = app.saveProfileSettings();
    await started.promise;
    assert.deepEqual(writes,[{full_name:'Private edit'}]);
    app.profile = {role:'tenant',id:'one',...change,full_name:'New context'};
    app.user = {id:app.profile.id};
    app.realtimeRefreshInProgress = true;
    db.rpc = ()=>({data:[]});
    app.loadSettingsData();
    read.resolve({data:[{tenant_id:'previous'}]});
    write.resolve({data:{id:'one',full_name:'Private edit'}});
    await Promise.all([links,save]);
    assert.equal(app.profile.full_name,'New context');
    assert.equal(app.settings.profileForm.fullName,'New context');
    assert.equal(app.settings.passwordForm.password,'');
    assert.equal(app.settings.tenantLandlords.length,0);
    assert.equal(app.settings.savingProfile,false);
    assert.equal(app.settings.message,'');
  });
}
