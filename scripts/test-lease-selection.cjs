'use strict';
// Exercise the real account client with isolated portfolio responses.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const program = new vm.Script(source + '\nmushavoApp()');

async function fixture(role = 'staff') {
  const rows = {}, pending = [];
  function portfolio(owner) {
    const lease = {id:'lease-'+owner,tenant_id:'tenant-'+owner,landlord_id:owner,status:'active'};
    rows.leases = [lease];
    rows.tenants = [{id:lease.tenant_id,landlord_id:owner,full_name:'Resident '+owner}];
    for (const table of ['payments','tenant_documents','tenant_reference_requests','deposit_settlements','lease_lifecycle_items']) {
      rows[table] = [{id:table+'-'+owner,lease_id:lease.id,landlord_id:owner}];
    }
  }
  function delay(table) {
    const started = Promise.withResolvers(), response = Promise.withResolvers();
    pending.push({table,started,response});
    return {started:started.promise,release:response.resolve};
  }
  const db = {
    rpc() { return {}; },
    from(table) {
      const data = rows[table] || [];
      return {
        select(){ return this; }, is(){ return this; }, eq(){ return this; }, neq(){ return this; },
        in(){ return this; }, order(){ return this; }, maybeSingle(){ return {data:data[0]}; },
        async then(resolve) {
          const index = pending.findIndex(gate => gate.table === table);
          if (index >= 0) {
            const [gate] = pending.splice(index,1);
            gate.started.resolve();
            const message = await gate.response.promise;
            if (message) return resolve({error:{message}});
          }
          resolve({data});
        }
      };
    }
  };
  const app = program.runInNewContext({window:{supabase:{createClient:()=>db}}});
  const state = app.tenantLease;
  const leader = role === 'management_leader';
  const context = leader ? app.managementContext : app.staffContext;
  context.activeLandlordId = 'A';
  context.relationships = ['A','B'].map(landlord_id => ({
    landlord_id, status:'approved', all_properties:true, can_view_properties:true, can_view_units:true,
    can_view_tenants:true, can_view_leases:true, can_view_payments:true
  }));
  Object.assign(app, {
    currentShell:'app', currentPage:'leases', profile:{id:'manager',role,staff_type:'freelancer',landlord_id:'A'},
    user:{id:'manager'}, permissions:app.permissionStateFromRow(context.relationships[0]),
    $refs:{selectedLeaseDocumentInput:{value:''},tenantDocumentInput:{value:''}},
    writeScopedState(){}, refreshCurrentPagePreservingView(){return this.loadTenantLeaseData();}
  });
  const select = () => app.viewLease(state.leases[0]);
  portfolio('A');
  await app.loadTenantLeaseData();
  await app.viewTenant(state.tenants[0]);
  await select();
  const change = () => leader ? app.switchManagementLandlord('B') : app.switchStaffLandlord('B');
  return {app,state,db,rows,change,portfolio,delay,select};
}

function checkLease(s,owner) {
  assert.equal(s.selectedLease.id,'lease-'+owner);
  assert.equal(s.selectedLeasePayments[0].id,'payments-'+owner);
  assert.equal(s.selectedLeaseLifecycleItems[0].id,'lease_lifecycle_items-'+owner);
  assert.equal(s.selectedLeaseDocuments[0].id,'tenant_documents-'+owner);
  assert.equal(s.selectedLeaseDepositSettlement.id,'deposit_settlements-'+owner);
  assert.equal(s.selectedLeaseReferenceRequests[0].id,'tenant_reference_requests-'+owner);
}
function checkCleared(s) {
  for (const key of ['selectedLease','selectedLeaseDepositSettlement','selectedTenant',
    'selectedLeaseDocumentFile','selectedTenantDocumentFile']) assert.equal(s[key],null,key);
  for (const key of ['selectedLeasePayments','selectedLeaseLifecycleItems','selectedLeaseDocuments',
    'selectedLeaseReferenceRequests','selectedTenantLeases','selectedTenantPayments']) assert.equal(s[key].length,0,key);
  assert.equal(s.referenceRequestForm.requesterEmail,'');
}

for (const role of ['staff','management_leader']) {
  test(role+' clears lease, reference, tenant and files before loading the next portfolio',async () => {
    const {app,state,portfolio,delay,change,select} = await fixture(role);
    checkLease(state,'A');
    state.selectedLeaseDocumentFile = state.selectedTenantDocumentFile = {name:'A.pdf'};
    state.referenceRequestForm.requesterEmail = 'a@example.invalid';
    app.$refs.selectedLeaseDocumentInput.value = app.$refs.tenantDocumentInput.value = 'A.pdf';
    portfolio('B');
    const gate = delay('leases'), switching = change();
    await gate.started;
    checkCleared(state);
    assert.equal(state.leases.length,0);
    assert.equal(app.$refs.selectedLeaseDocumentInput.value,'');
    assert.equal(app.$refs.tenantDocumentInput.value,'');
    gate.release();
    assert.equal(await switching,true);
    checkCleared(state);
    await select();
    checkLease(state,'B');
  });
}

test('cancelling or failing a switch preserves the original lease, draft and selected file',async () => {
  const {app,state,db,change} = await fixture();
  state.selectedLeaseDocumentFile = {name:'A.pdf'};
  state.showLeaseForm = true;
  app.requestConfirm = async () => false;
  assert.equal(await change(),false);
  checkLease(state,'A');
  app.requestConfirm = async () => true;
  db.rpc = () => ({error:{message:'Cannot switch'}});
  assert.equal(await change(),false);
  checkLease(state,'A');
  assert.equal(state.showLeaseForm,true);
  assert.equal(state.selectedLeaseDocumentFile.name,'A.pdf');
});

test('after a refresh removes access, a stale row or unit link cannot reopen the lease',async () => {
  const {app,state,rows} = await fixture();
  const old = state.selectedLease;
  rows.leases = rows.tenants = [];
  await app.loadTenantLeaseData();
  checkCleared(state);
  await app.viewLease(old);
  app.propertyUnit.currentLease = old;
  app.navigate = async () => {};
  await app.viewCurrentUnitLease();
  checkCleared(state);
});

for (const table of ['leases','payments','tenant_documents']) {
  for (const failure of [false,true]) {
    test('old '+table+(failure ? ' errors' : ' rows')+' cannot replace the new portfolio',async () => {
      const {app,state,portfolio,delay,change,select} = await fixture();
      const gate = delay(table);
      const pending = table === 'leases' ? app.loadTenantLeaseData() : select();
      await gate.started;
      portfolio('B');
      assert.equal(await change(),true);
      await select();
      gate.release(failure ? 'Previous portfolio failed' : '');
      await pending;
      assert.equal(state.error,'');
      assert.equal(state.leases[0].id,'lease-B');
      checkLease(state,'B');
    });
  }
}

test('sign-out invalidates late tenant payments and clears all details',async () => {
  const {app,state,delay} = await fixture();
  const gate = delay('payments'), pending = app.viewTenant(state.tenants[0]);
  await gate.started;
  app.resetSessionState();
  gate.release();
  await pending;
  checkCleared(state);
});
