// Exercise the client with disposable accounts and controllable RPC responses.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const {readFileSync} = require('node:fs');
const html = readFileSync(require.resolve('../client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');

function fixture(plan='growth') {
  const calls = [];
  const db = {rpc(method) {
    const result = Promise.withResolvers();
    const call = {method,...result};
    calls.push(call);
    return Object.assign(result.promise,{
      select(columns) {call.columns = columns; return this;},
      not(...filter) {call.filter = filter; return this;}
    });
  }};
  const app = client.runInNewContext({window:{supabase:{createClient:()=>db}}});
  Object.assign(app,{user:{id:'owner'},profile:{id:'owner',role:'landlord'},
    currentShell:'app',currentPage:'dashboard',navigationToken:1,
    subscription:{status:'active',subscription_plan:plan,expires_at:'2099-01-01'}});
  const start = () => {
    const pending = app.loadOwnerListingSummary();
    return {...calls.at(-1),pending};
  };
  return {app,calls,start};
}

const row = (listing_id,listing_status,public_visible=false,landlord_id='owner') =>
  ({landlord_id,listing_id,listing_status,public_visible});
const empty = {published:0,draft:0,paused:0,hidden:0};

for (const plan of ['growth','free']) {
  test(plan+' owner counts only their saved listings and requires explicit public visibility', async () => {
    const {app,calls,start} = fixture(plan);
    const request = start();
    assert.equal(app.dashboard.listings.loading,true);
    assert.equal(app.dashboard.listings.counts,null);
    request.resolve({data:[
      row('a','published',true),row('b','draft'),row('c','paused'),row('d','published',false),
      row('e','published',null),row('f','published','true'),row('g','published',true,'other'),
      row(null,'published',true),row('i','published',true,null),row('j','draft')
    ]});
    await request.pending;
    assert.equal(app.dashboard.listings.loading,false);
    assert.deepEqual({...app.dashboard.listings.counts},{published:1,draft:2,paused:1,hidden:3});
    assert.deepEqual(calls.map(call=>call.method),['get_manageable_listing_units']);
    assert.deepEqual(request.columns.split(',').map(c=>c.trim()).sort(),
      ['landlord_id','listing_id','listing_status','public_visible']);
    assert.deepEqual(request.filter,['listing_id','is',null]);
    assert.equal(app.leads.items.length+app.leads.units.length,0);
  });
}

test('other account types, mismatched identities and off-dashboard sessions cannot request owner totals', async () => {
  const {app,calls} = fixture();
  for (const role of ['staff','management_staff','management_leader','super_admin','admin_staff','tenant']) {
    app.profile.role = role;
    await app.loadOwnerListingSummary();
  }
  app.profile.role = 'landlord';
  app.currentPage = 'leads';
  await app.loadOwnerListingSummary();
  app.currentPage = 'dashboard';
  app.currentShell = 'login';
  await app.loadOwnerListingSummary();
  app.currentShell = 'app';
  app.user.id = 'replacement';
  await app.loadOwnerListingSummary();
  app.user = null;
  await app.loadOwnerListingSummary();
  assert.equal(calls.length,0);
  assert.equal(app.dashboard.listings.counts,null);
});

test('a later dashboard refresh wins over delayed errors and unit results', async () => {
  const {app,start} = fixture();
  const old = start(), offline = start(), current = start();
  offline.reject(Error('offline'));
  await offline.pending;
  assert.equal(app.dashboard.listings.loading,true);
  current.resolve({data:[row('private','published',false)]});
  await current.pending;
  old.resolve({data:[row('previous','published',true)]});
  await old.pending;
  assert.deepEqual({...app.dashboard.listings.counts},{...empty,hidden:1});
  assert.equal(app.dashboard.listings.error,'');
  assert.equal(app.dashboard.listings.loading,false);
});

test('leaving, changing accounts or signing out invalidates a pending dashboard read', async () => {
  for (const change of [
    app => app.navigationToken++,
    app => app.currentPage = 'properties',
    app => app.currentShell = 'suspended',
    app => app.profile.role = 'staff',
    app => app.profile.id = 'new-owner',
    app => app.user.id = 'new-owner',
    app => {
      app.resetSessionState();
      Object.assign(app,{user:{id:'owner'},profile:{id:'owner',role:'landlord'},
        currentShell:'app',currentPage:'dashboard',navigationToken:1});
    }
  ]) {
    const {app,start} = fixture();
    const request = start();
    change(app);
    request.resolve({data:[row('previous','published',true)]});
    await request.pending;
    assert.equal(app.dashboard.listings.counts,null);
  }
});

test('a new owner never sees a previous total and a failed request is distinct from zero listings', async () => {
  const {app,start} = fixture();
  const first = start();
  first.resolve({data:[row('a','published',true)]});
  await first.pending;
  assert.equal(app.dashboard.listings.counts.published,1);
  app.user.id = app.profile.id = 'next';
  const failure = start();
  assert.equal(app.dashboard.listings.counts,null);
  failure.resolve({error:{message:'private database details'}});
  await failure.pending;
  assert.equal(app.dashboard.listings.counts,null);
  assert.ok(app.dashboard.listings.error);
  assert.doesNotMatch(app.dashboard.listings.error,/private database details/);
  assert.equal(app.dashboard.listings.loading,false);
  assert.equal(app.dashboard.error,'');
  const retry = start();
  retry.resolve({data:[]});
  await retry.pending;
  assert.equal(app.dashboard.listings.error,'');
  assert.deepEqual({...app.dashboard.listings.counts},empty);
  app.resetSessionState();
  assert.equal(app.dashboard.listings.counts,null);
});

test('owner listing responsibility and refresh triggers use the property assignment', () => {
  const {app} = fixture();
  for (const [publishing_scope,label] of [
    ['self','Self-managed'],['ipm','Managed by IPM'],['pmc','Managed by PMC'],[null,'Management unavailable']
  ]) assert.equal(app.listingManagerLabel({publishing_scope}),label);
  for (const table of ['unit_listings','landlord_subscriptions','staff_permissions',
    'management_landlord_permissions','management_staff_permissions','management_companies']) {
    assert.ok(app.realtimeTables().includes(table));
    assert.ok(app.pageRealtimeTables('dashboard').has(table));
    assert.ok(app.pageRealtimeTables('leads').has(table));
  }
});
