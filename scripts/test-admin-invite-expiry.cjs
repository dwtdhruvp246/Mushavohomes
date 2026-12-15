// Synthetic browser clock and PostgREST responses. All invite handling is the real client.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname,'..','client.html'),'utf8');
const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m=>m[1]).find(body=>body.includes('function mushavoApp()'));
const client = new vm.Script(script+'\nmushavoApp()');
const roles = ['landlord','staff','management_leader','admin_staff'];
const start = Date.parse('2035-04-10T00:00:00Z');
const iso = ms=>new Date(start+ms).toISOString();
function invite(role,offset,extra={}) {
  const id = role+offset;
  return {id,role,token:id,email:id+'@example.invalid',country_id:'zw',landlord_id:null,
    created_at:iso(-86400000),expires_at:iso(offset),used:false,
    metadata:{full_name:'Guest',staff_type:'freelancer',company_name:'Example',country_ids:['zw','my']},
    ...extra};
}

async function fixture(invites,role='super_admin') {
  let now = start, timer;
  const writes = [], reads = [], copies = [];
  const tables = {countries:[{id:'zw'},{id:'my'}],invite_tokens:invites};
  const db = {rpc:async()=>({data:[]}),from(table) {
    let rows = tables[table] || [];
    return {
      select(){return this;},order(){return this;},
      eq(k,v){rows=rows.filter(r=>r[k]===v);return this;},
      is(k,v){rows=rows.filter(r=>(r[k]??null)===v);return this;},
      gt(k,v){reads.push([k,'gt',v]);rows=rows.filter(r=>Date.parse(r[k])>now);return this;},
      lte(k,v){reads.push([k,'lte',v]);rows=rows.filter(r=>Date.parse(r[k])<=now);return this;},
      maybeSingle(){return {data:structuredClone(rows[0])};},
      insert(payload){
        writes.push({table,payload});
        const fresh = {id:'fresh',used:false,created_at:new Date(now).toISOString(),...payload};
        if (table==='invite_tokens') invites.push(fresh);
        rows=[fresh];
        return this;
      },
      single(){return {data:rows[0]};},
      then(resolve){resolve({data:structuredClone(rows)});}
    };
  }};
  const window = {supabase:{createClient:()=>db},location:{href:'https://test.invalid/client.html'},
    setTimeout(fn,delay){timer={fn,delay};return 1;},clearTimeout(){timer=null;}};
  const app = client.runInNewContext({window,URL,Date:class extends Date {
    constructor(...args){super(...(args.length ? args : [now]));}
    static now(){return now;}
  }});
  Object.assign(app,{profile:{id:'me',role,country_ids:['zw']},user:{id:'me'},currentShell:'super_admin',
    confirmRecentSignIn:async()=>true,requestConfirm:async()=>true,generateSecureToken:()=>'fresh-token',
    copyText:async link=>copies.push(link),$nextTick(){}});
  await app.loadSuperAdminData();
  return {app,writes,reads,copies,row:id=>app.adminInviteRows().find(r=>r.invite_id===id),
    advance(ms,wake=true){now+=ms;if(wake)timer.fn();},delay:()=>timer?.delay};
}

for (const role of roles) test(role+' requires a valid unused invitation strictly after now',async()=>{
  const rows = [-1,0,1,20,30,40].map(ms=>invite(role,ms));
  rows[3].used=true;
  rows[4].expires_at='broken';
  rows[5].expires_at=null;
  const f = await fixture(rows);
  for (const ms of [-1,0]) {
    assert.equal(f.row(role+ms).invite_link,'');
    assert.equal(f.row(role+ms).invite_expired,true);
    assert.equal(f.row(role+ms).can_replace_invite,true);
  }
  assert.equal(f.row(role+20),undefined);
  for (const ms of [30,40]) {
    assert.equal(f.row(role+ms).invite_link,'');
    assert.equal(f.row(role+ms).can_replace_invite,false);
  }
  const live = f.row(role+1);
  assert.equal(f.delay(),1);
  assert.ok(live.invite_link.endsWith('#invite='+role+1));
  await f.app.useAdminInvite(live.invite_link);
  await f.app.useAdminInvite(live.invite_link,'QR');
  assert.deepEqual(f.reads,[['expires_at','gt','now'],['expires_at','gt','now']]);
  assert.equal(f.app.qrDialog.open,true);
  f.app.admin.generatedInviteLink=live.invite_link;
  const cached=live.invite_link;
  f.advance(1);
  assert.equal(f.app.qrDialog.open,false);
  assert.equal(f.app.admin.generatedInviteLink,'');
  assert.equal(live.invite_link,'');
  assert.equal(live.can_replace_invite,true);
  await f.app.useAdminInvite(cached);
  await f.app.useAdminInvite(cached,'QR');
  assert.deepEqual(f.copies,[cached]);
  assert.equal(f.app.qrDialog.open,false);
  assert.equal(f.delay(),undefined);
});

test('a sleeping tab, revoked token or newly used invite cannot share a cached link',async()=>{
  for (const change of ['sleep','used','token','email','country']) {
    const source=invite('landlord',100);
    const f=await fixture([source]);
    const cached=f.row(source.id).invite_link;
    if (change==='sleep') f.advance(100,false);
    if (change==='used') source.used=true;
    if (change==='token') source.token='rotated';
    if (change==='email') source.email='different@example.invalid';
    if (change==='country') source.country_id='my';
    await f.app.useAdminInvite(cached,change==='used' ? 'QR' : '');
    assert.deepEqual(f.copies,[]);
    assert.equal(f.app.qrDialog.open,false);
    assert.equal(f.row(source.id).invite_link,'');
  }
});

test('admin staff cannot share or replace team, unassigned or out-of-country invitations',async()=>{
  for (const source of [invite('admin_staff',0),invite('staff',0,{country_id:'my'}),
    invite('management_leader',0,{country_id:null}),invite('landlord',1,{country_id:'my'})]) {
    const f=await fixture([source],'admin_staff');
    const row=f.row(source.id);
    assert.equal(row.invite_link,'');
    assert.equal(row.can_replace_invite,false);
    await f.app.useAdminInvite(row);
    assert.equal(f.app.admin.modal,'');
    assert.deepEqual(f.reads,[]);
  }
  const source=invite('staff',0);
  const f=await fixture([source],'admin_staff');
  f.app.profile.country_ids=['my'];
  await f.app.useAdminInvite(f.row(source.id));
  assert.equal(f.app.admin.modal,'');
  assert.deepEqual(f.reads,[]);
});

for (const [role,formKey,create] of [
  ['landlord','addForm','createLandlordInvite'],['staff','freelancerForm','createFreelancerInvite'],
  ['management_leader','managementAddForm','createManagementInvite'],['admin_staff','adminTeamForm','createAdminTeamStaffInvite']
]) test(role+' replacement uses the existing country-scoped form, sign-in and fresh 48-hour token',async()=>{
  const old=invite(role,-1);
  const f=await fixture([old],role==='admin_staff'?'super_admin':'admin_staff');
  const {app,writes}=f;
  await app.useAdminInvite(f.row(old.id));
  const form=app.admin[formKey];
  assert.equal(form.email,old.email);
  assert.equal(form.countryId,'zw');
  if (role==='admin_staff') assert.deepEqual([...form.countryIds],['zw','my']);
  if (role==='management_leader') form.expiresAt='2035-04-20';
  app.confirmRecentSignIn=async()=>false;
  await app[create]();
  assert.deepEqual(writes,[]);
  app.confirmRecentSignIn=async()=>true;
  await app[create]();
  const fresh=writes[0].payload;
  assert.equal(fresh.token,'fresh-token');
  assert.equal(fresh.expires_at,iso(48*3600000));
  assert.equal(fresh.email,old.email);
  assert.equal(fresh.country_id,'zw');
  assert.equal(fresh.role,role);
  assert.equal(old.expires_at,iso(-1));
  assert.equal(f.row(old.id).can_replace_invite,false);
  assert.ok(f.row('fresh').invite_link.endsWith('#invite=fresh-token'));
  if (role==='landlord') assert.equal(writes[1].payload.subscription_plan,'free');
});

test('replacement fails closed if another admin changes the invitation or the actor loses access',async()=>{
  const team=invite('admin_staff',0);
  const changed=await fixture([team]);
  team.metadata.country_ids=['zw'];
  await changed.app.useAdminInvite(changed.row(team.id));
  assert.equal(changed.app.admin.modal,'');
  assert.deepEqual(changed.writes,[]);

  const old=invite('landlord',0);
  const {app,row,writes}=await fixture([old],'admin_staff');
  await app.useAdminInvite(row(old.id));
  assert.equal(app.admin.addForm.email,old.email);
  app.confirmRecentSignIn=async()=>{app.profile.country_ids=['my'];return true;};
  await app.createLandlordInvite();
  assert.deepEqual(writes,[]);
  assert.equal(app.admin.saving,false);
});

test('an accepted invitation disappears on refresh, including a generated link and open QR',async()=>{
  const source=invite('management_leader',60000);
  const {app,row}=await fixture([source]);
  app.admin.generatedInviteLink=row(source.id).invite_link;
  await app.useAdminInvite(app.admin.generatedInviteLink,'QR');
  assert.equal(app.qrDialog.open,true);
  source.used=true;
  await app.loadSuperAdminData();
  assert.equal(row(source.id),undefined);
  assert.equal(app.admin.generatedInviteLink,'');
  assert.equal(app.qrDialog.open,false);
});
