// Exercise both invitation entry points and the tenant inbox without external writes.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const html = require('node:fs').readFileSync(require('node:path').join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(code => code.includes('function mushavoApp()'));
const script = new vm.Script(source + '\nmushavoApp()');

function invitation(unit) {
  const sends = [], replies = [];
  const db = {async rpc(name, params) {
    if (name === 'search_tenant_by_email') return replies.shift() || {data:[{email:params.p_email,account_found:true}]};
    assert.equal(name,'create_tenant_invite');
    sends.push([params.p_landlord_id,params.p_email]);
    return {data:'request'};
  }};
  const app = script.runInNewContext({window:{supabase:{createClient:()=>db}}});
  Object.assign(app,{profile:{id:'owner',role:'landlord'},user:{id:'owner'},
    async loadTenantLeaseData(){},async loadPropertyUnitData(){},buildPublicSignupLink:()=>'/tenant-signup.html'});
  const state = unit ? app.propertyUnit : app.tenantLease;
  app.propertyUnit.selectedUnit = {id:'unit',status:'vacant'};
  return {app,state,sends,replies,
    email(value){ if(unit) state.assignForm.tenantEmail = value; else state.lookup.email = value; },
    search:()=>unit ? app.searchTenantForUnitAssignment() : app.searchTenantByEmail(),
    send:()=>unit ? app.createUnitTenantInvite() : app.inviteFoundTenant(),
    result:()=>unit ? state.assignForm.tenantLookup : state.lookup.result,
    link:()=>unit ? state.assignForm.tenantInviteLink : state.generatedInviteLink};
}

for (const unit of [true,false]) {
  const scope = unit ? 'unit assignment' : 'tenant panel';
  const a = 'first@example.invalid', b = 'second@example.invalid';
  test(scope+' rejects a stale recipient even if input events are bypassed',async () => {
    const f = invitation(unit);
    f.email(a);
    await f.search();
    f.email(b);
    await f.send();
    assert.deepEqual(f.sends,[]);
    f.email('  SECOND@example.invalid ');
    await f.search();
    await Promise.all([f.send(),f.send()]);
    assert.deepEqual(f.sends,[['owner',b]]);
    assert.equal(f.result(),null);
    assert.equal(f.state.saving,false);
  });
  test(scope+' ignores a late search even after the original address is retyped',async () => {
    const f = invitation(unit), old = Promise.withResolvers();
    f.replies.push(old.promise);
    f.email(a);
    const pending = f.search();
    f.email(b);
    f.app.clearTenantSearch(unit);
    f.email(a);
    await f.search();
    old.resolve({data:[{email:a,account_found:false}]});
    await pending;
    assert.equal(f.result().account_found,true);
    await f.send();
    assert.deepEqual(f.sends,[['owner',a]]);
  });
  test(scope+' requires a new match after a portfolio change or unexpected search response',async () => {
    const f = invitation(unit);
    f.email(a);
    f.replies.push({data:[{email:b,account_found:true}]});
    await f.search();
    assert.equal(f.result(),null);
    await f.search();
    f.app.currentLandlordId = ()=>'other';
    await f.send();
    assert.deepEqual(f.sends,[]);
  });
  test(scope+' clears a generated signup link when the address changes',async () => {
    const f = invitation(unit);
    f.email(a);
    f.replies.push({data:[{email:a,account_found:false}]});
    await f.search();
    if (unit) await f.send();
    else { f.app.prepareNewTenantInvite(); await f.app.addTenantInvite(); }
    assert.equal(f.link(),'/tenant-signup.html');
    f.email(b);
    f.app.clearTenantSearch(unit);
    assert.ok(!f.link());
    assert.ok(!f.result());
    assert.deepEqual(f.sends,[]);
  });
}

function inbox() {
  const notices = Array.from({length:80},(_,i) => ({id:'notice'+i,type:'notice',profile_id:'me',is_read:true}));
  const pending = Array.from({length:165},(_,i) => ({id:'row'+i,profile_id:'me',landlord_id:'owner',
    type:i%2 ? 'tenant_link_request' : 'tenant_reference_request',response_status:'pending',
    related_id:'ref'+i,is_read:i%3===0}));
  const entries = [pending[0],...notices,...pending.slice(1),{...pending[1],id:'other',profile_id:'other'},
    {...pending[2],id:'finished',response_status:'accepted'}];
  const pages = [], chunks = [];
  const db = {from(table) {
    let rows = entries;
    return {
      select(){return this;},order(){return this;},
      eq(key,value){rows=rows.filter(r=>r[key]===value);return this;},
      in(key,ids){
        if (table==='tenant_reference_requests') {
          chunks.push(ids.length);
          return {data:ids.map(id=>({id,landlord_id:'owner',requester_name:'Agent',requester_email:'agent@example.invalid',
            purpose:'Reference',consent_status:'pending'}))};
        }
        rows=rows.filter(r=>ids.includes(r[key]));
        return this;
      },
      limit(n){return {data:rows.slice(0,n),count:rows.length};},
      range(a,b){pages.push(a);return {data:rows.slice(a,b+1),count:rows.length};}
    };
  }};
  const app = script.runInNewContext({window:{supabase:{createClient:()=>db}}});
  app.profile={id:'me',role:'tenant'};
  return {app,db,pages,chunks};
}

test('older read and unread decisions are pinned once, scoped, and actionable across pages',async () => {
  const {app,pages,chunks} = inbox();
  await app.loadNotifications();
  const rows = app.notifications.items;
  assert.equal(app.notifications.error,'');
  assert.deepEqual(pages,[0,80,160]);
  assert.deepEqual(chunks,[50,33]);
  assert.equal(rows.length,165+79);
  assert.equal(new Set(rows.map(n=>n.id)).size,rows.length);
  assert.ok(rows.every(n=>n.profile_id==='me' && n.id!=='finished'));
  assert.ok(rows.slice(0,165).every(n=>app.tenantRequestStatus(n)==='pending' || app.tenantReferenceStatus(n)==='pending'));
  assert.equal(rows[165].id,'notice0');
});

test('leaving the account while pending requests load discards the old inbox',async () => {
  const {app,db} = inbox(), from = db.from, started = Promise.withResolvers(), release = Promise.withResolvers();
  db.from = table => {
    const query = from(table), range = query.range;
    query.range = async (...args) => {started.resolve(); await release.promise; return range(...args);};
    return query;
  };
  const loading = app.loadNotifications();
  await started.promise;
  app.profile = {id:'other',role:'tenant'};
  release.resolve();
  await loading;
  assert.equal(app.notifications.items.length,0);
});

test('other roles keep their normal 80 notification limit',async () => {
  const {app,pages,chunks} = inbox();
  app.profile.role='landlord';
  await app.loadNotifications();
  assert.equal(app.notifications.items.length,80);
  assert.deepEqual([pages,chunks],[[],[]]);
});
