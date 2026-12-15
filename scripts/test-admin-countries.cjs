// Execute the real editor against intercepted requests only.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(source => source.includes('function mushavoApp()'));
const client = new vm.Script(script + '\nmushavoApp()');
function fixture() {
  const requests = [];
  const db = {
    async rpc(name,args) {
      requests.push([name,structuredClone(args)]);
      return {data:args.p_staff_id};
    },
    from(table) {
      const filters = {};
      const request = {
        update(fields) { requests.push([table,structuredClone(fields),filters]); return request; },
        eq(k,v) { filters[k]=v; return request; }
      };
      return request;
    }
  };
  const app = client.runInNewContext({window:{supabase:{createClient:()=>db}}});
  Object.assign(app,{
    profile:{id:'actor',role:'super_admin'},
    confirmRecentSignIn:async()=>true,
    loadSuperAdminData:async()=>{requests.push(['refresh']);}
  });
  const original = {id:'member',accepted:true,full_name:'Staff',email:'team@example.invalid',
    country_id:'zw',country_ids:['zw','my']};
  app.openAdminTeamStaffEdit(original);
  const admin = app.admin;
  Object.assign(admin.adminTeamForm,{fullName:'Updated',phone:'222',countryIds:['za','zw','za']});
  return {app,admin,db,requests,original};
}

test('accepted staff profile and country edits use one save and refresh after confirmation',async () => {
  const {app,admin,requests} = fixture();
  await app.saveAdminTeamStaff();
  assert.deepEqual(requests,[['save_admin_staff_countries',{
    p_staff_id:'member',p_full_name:'Updated',p_email:'team@example.invalid',p_phone:'222',
    p_country_ids:['za','zw'],p_expected_country_ids:['zw','my']
  }],['refresh']]);
  assert.equal(admin.saving,false);
  assert.equal(admin.modal,'');
  assert.equal(admin.message,'Admin staff updated.');
});

for (const failure of ['interrupted','offline','unconfirmed']) {
  test('a failed staff edit keeps all countries and the draft for review when '+failure,async () => {
    const {app,admin,db,requests,original} = fixture();
    db.rpc = async name => {
      requests.push(name);
      if (failure==='offline') throw new Error('Connection interrupted');
      if (failure==='unconfirmed') return {data:'another account'};
      return {error:{message:'Assignment interrupted'}};
    };
    await app.saveAdminTeamStaff();
    assert.deepEqual(requests,['save_admin_staff_countries']);
    assert.equal(admin.modal,'admin-team-edit');
    assert.equal(admin.saving,false);
    assert.ok(admin.formError);
    assert.equal(admin.message,'');
    assert.deepEqual(original.country_ids,['zw','my']);
    assert.deepEqual(admin.adminTeamForm.countryIds,['za','zw','za']);
  });
}

test('a cancelled sign-in, account change, stale form or empty country list cannot save',async () => {
  for (const action of ['cancel','actor','close','switch','scope','empty','change']) {
    const {app,admin,requests,original} = fixture();
    if (action==='empty') admin.adminTeamForm.countryIds=[];
    if (action==='scope') app.profile.role='admin_staff';
    app.confirmRecentSignIn = async () => {
      if (action==='close') app.closeAdminModal();
      if (action==='change') admin.adminTeamForm.countryIds=['zw'];
      if (action==='actor') app.profile.id='other';
      if (action==='switch') app.openAdminTeamStaffEdit({...original,id:'different'});
      return action!=='cancel';
    };
    await app.saveAdminTeamStaff();
    assert.deepEqual(requests,[],action);
    assert.equal(admin.saving,false);
    if (action==='empty') assert.match(admin.formError,/at least one country/);
  }
});

test('a duplicate submit cannot start a second replacement or close a newer editor', async () => {
  const {app,admin,db,requests,original} = fixture();
  const started=Promise.withResolvers(), done=Promise.withResolvers();
  db.rpc = async name => { requests.push(name); started.resolve(); return done.promise; };
  const first = app.saveAdminTeamStaff();
  await started.promise;
  await app.saveAdminTeamStaff();
  app.closeAdminModal();
  app.openAdminTeamStaffEdit({...original,id:'second'});
  done.resolve({data:'member'});
  await first;
  assert.deepEqual(requests,['save_admin_staff_countries']);
  assert.equal(admin.selectedRow.id,'second');
  assert.equal(admin.modal,'admin-team-edit');
  assert.equal(admin.message,'');
});

test('pending staff invites still update the invitation only and retain unrelated metadata', async () => {
  const {app,admin,requests} = fixture();
  app.openAdminTeamStaffEdit({invite_id:'invite',accepted:false,email:'team@example.invalid',full_name:'Team',
    country_id:'my',country_ids:['my'],metadata:{retained:true}});
  admin.adminTeamForm.countryIds=['zw','za'];
  await app.saveAdminTeamStaff();
  assert.deepEqual(requests,[['invite_tokens',{email:'team@example.invalid',country_id:'zw',
    metadata:{retained:true,full_name:'Team',phone:'',country_id:'zw',country_ids:['zw','za']}},
    {id:'invite',role:'admin_staff'}],['refresh']]);
});
