const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const html = read('client.html');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));

// Use the shipped reactive objects without starting DOM observation or making network requests.
const runtime = {window:{Element:class {}},document:{createElement:()=>({})},MutationObserver:class {},queueMicrotask() {}};
vm.runInNewContext(read('assets/alpine.js'), runtime);
const { reactive } = runtime.window.Alpine;

function fixture(role = 'landlord', insert, rpc = () => ({})) {
  const writes = [];
  const db = {rpc, from(table) {
    assert.equal(table, 'units');
    return {insert(row) { writes.push({...row}); return insert?.() || {}; }};
  }};
  const app = reactive(vm.runInNewContext(source + '\nmushavoApp()', {
    window:{supabase:{createClient:()=>db}},sessionStorage:{setItem() {}}
  }));
  const relationships = ['owner1','owner2'].map(landlord_id => ({
    landlord_id, status:'approved', can_view_properties:true, can_view_units:true, can_add_units:true, all_properties:true
  }));
  Object.assign(app,{
    currentShell:'app',currentPage:'properties',
    profile:{id:role === 'landlord' ? 'owner1' : 'manager',role,landlord_id:'owner1'},
    permissions:app.permissionStateFromRow(relationships[0]),
    loadPropertyUnitData(){},loadDashboardData(){},writeScopedState(){},refreshCurrentPagePreservingView(){}
  });
  for (const context of [app.staffContext,app.managementContext]) {
    Object.assign(context,{activeLandlordId:'owner1',relationships});
  }
  const state = app.propertyUnit;
  const properties = [{id:'A',landlord_id:'owner1'},{id:'B',landlord_id:role === 'landlord' ? 'owner1' : 'owner2'}];
  app.refreshCurrentPagePreservingView = () => { state.properties = properties; };
  state.properties = properties;
  const open = id => {
    app.togglePropertyUnits(id);
    app.toggleAddUnitForm(id);
    assert.equal(state.showAddUnitForm,true);
  };
  open('A');
  Object.assign(state.unitForm,{unitNumber:'A-12',bedrooms:3,bathrooms:2,monthlyRent:850});
  return {app,state,open,writes};
}

test('the Add Unit buttons and the submit handler use the displayed building', () => {
  assert.match(html, /@click="toggleAddUnitForm\(property\.id\)"/);
  assert.match(html, /@submit.prevent="addUnit\(property\.id\)"/);
});

test('switching buildings isolates all fields and saves only the intended draft', async () => {
  const {app,state,writes,open} = fixture();
  open('B');
  assert.equal(state.unitForm.unitNumber,'');
  assert.equal(state.unitForm.bedrooms,1);
  assert.equal(state.unitForm.bathrooms,1);
  assert.equal(state.unitForm.monthlyRent,0);
  state.unitForm.unitNumber = 'B-14';
  open('A');
  await app.addUnit('A');
  assert.deepEqual(writes,[{property_id:'A',unit_number:'A-12',currency_code:'USD',monthly_rent:850,bedrooms:3,bathrooms:2,status:'vacant'}]);
  assert.equal(state.showAddUnitForm,false);
  open('B');
  assert.equal(state.unitForm.unitNumber,'B-14');
  open('A');
  assert.equal(state.unitForm.unitNumber,'');
});

test('closing a building retains its draft, explicit Cancel clears it', () => {
  const {app,state,open} = fixture();
  app.togglePropertyUnits('A');
  open('A');
  assert.equal(state.unitForm.unitNumber,'A-12');
  app.toggleAddUnitForm('A');
  app.toggleAddUnitForm('A');
  assert.equal(state.unitForm.unitNumber,'');
  assert.equal(state.unitForm.monthlyRent,0);
});

for (const role of ['staff','management_leader']) {
  test(role + ' switches landlords without moving the unit draft', async () => {
    const {app,state,open,writes} = fixture(role);
    const change = id => role === 'staff' ? app.switchStaffLandlord(id) : app.switchManagementLandlord(id);
    assert.equal(await change('owner2'),true);
    assert.equal(state.showAddUnitForm,false);
    open('B');
    assert.equal(state.unitForm.unitNumber,'');
    await app.addUnit('A');
    assert.equal(writes.length,0);
    assert.equal(await change('owner1'),true);
    open('A');
    assert.equal(state.unitForm.unitNumber,'A-12');
  });
}

test('an unsuccessful IPM switch preserves the original draft', async () => {
  const {app,state} = fixture('staff',null,()=>({error:{message:'Offline'}}));
  assert.equal(await app.switchStaffLandlord('owner2'),false);
  assert.equal(state.selectedPropertyId,'A');
  assert.equal(state.unitForm.monthlyRent,850);
});

test('a late refresh cannot replace a more recent building selection', async () => {
  const {app,state,open,writes} = fixture();
  const snapshot = app.captureViewState();
  open('B');
  state.unitForm.unitNumber = 'B-14';
  app.restoreViewState(snapshot);
  assert.equal(state.selectedPropertyId,'B');
  await app.addUnit('B');
  assert.equal(writes[0].property_id,'B');
  assert.equal(writes[0].unit_number,'B-14');
});

test('a changed property, owner, actor or permission blocks submission', async () => {
  for (const change of [
    ({state})=>{state.selectedPropertyId='B';},
    ({state})=>{state.properties[0].landlord_id='owner2';},
    ({state})=>{state.properties=[];},
    ({app})=>{app.profile.id='different';},
    ({app})=>{app.permissions.can_add_units=false;}
  ]) {
    const ctx = fixture('management_staff');
    change(ctx);
    await ctx.app.addUnit('A');
    assert.equal(ctx.writes.length,0);
    assert.ok(ctx.state.error);
  }
});

test('a failed save keeps the draft and retry is possible without a duplicate submit', async () => {
  let complete;
  const {app,state,writes} = fixture('landlord',()=>new Promise(resolve=>{complete=resolve;}));
  const first = app.addUnit('A');
  app.togglePropertyUnits('B');
  await app.addUnit('A');
  assert.equal(writes.length,1);
  assert.equal(state.selectedPropertyId,'A');
  complete({error:{message:'Retry later'}});
  await first;
  assert.equal(state.saving,false);
  assert.equal(state.unitForm.unitNumber,'A-12');
  const retry = app.addUnit('A');
  complete({});
  await retry;
  assert.deepEqual(writes[0],writes[1]);
  assert.equal(state.showAddUnitForm,false);
});

test('archiving a building or resetting the session clears the relevant drafts', async () => {
  const {app,state,open} = fixture();
  open('B');
  state.unitForm.unitNumber = 'B-14';
  app.requestConfirm = async () => true;
  app.changeUnitOccupancy = async () => true;
  await app.deleteProperty(state.properties[0]);
  assert.equal(state.unitDrafts.A,undefined);
  assert.equal(state.unitForm.unitNumber,'B-14');
  app.resetSessionState();
  assert.equal(state.selectedPropertyId,'');
  assert.equal(state.showAddUnitForm,false);
  assert.equal(Object.keys(state.unitDrafts).length,0);
  assert.equal(state.unitForm.unitNumber,undefined);
});

test('cached properties from the previous IPM portfolio cannot reopen a saved draft', async () => {
  const {app,state,open,writes} = fixture('staff');
  await app.switchStaffLandlord('owner2');
  app.togglePropertyUnits('A');
  app.toggleAddUnitForm('A');
  assert.equal(state.showAddUnitForm,false);
  assert.equal(state.unitForm.unitNumber,undefined);
  await app.addUnit('A');
  assert.equal(writes.length,0);
  open('B');
  assert.equal(state.unitForm.unitNumber,'');
});

test('a company leader can use the multi-owner list and keep separate drafts', async () => {
  const {app,state,open,writes} = fixture('management_leader');
  open('B');
  assert.equal(state.unitForm.unitNumber,'');
  state.unitForm.unitNumber = 'B-12';
  await app.addUnit('B');
  assert.equal(writes[0].property_id,'B');
  open('A');
  assert.equal(state.unitForm.unitNumber,'A-12');
});

test('late portfolio navigation cannot replace a chosen building or lock a pending save', async () => {
  let finishLoading, finishSaving;
  const {app,state,open,writes} = fixture('management_leader',()=>new Promise(resolve=>{finishSaving=resolve;}));
  state.properties[0].name = 'First';
  state.properties[1].name = 'Second';
  state.properties[1].landlord_id = 'owner1';
  const started = new Promise(resolve=>{
    app.navigate = () => new Promise(done=>{finishLoading=done; resolve();});
  });
  const pending = app.openManagementLandlordProperties('owner1');
  await started;
  open('B');
  state.unitForm.unitNumber = 'B-14';
  const saving = app.addUnit('B');
  finishLoading();
  await pending;
  finishSaving({});
  await saving;
  assert.equal(state.selectedPropertyId,'B');
  assert.equal(state.saving,false);
  assert.equal(state.unitDrafts.B,undefined);
  assert.equal(writes[0].property_id,'B');
});
