// Exercise the actual inspection selector and tenant review handlers with synthetic tenancies.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');

function fixture(role) {
  const calls = [];
  const db = {async rpc(name,args) { calls.push({name,args}); return {data:{id:'saved'}}; }};
  const app = client.runInNewContext({window:{supabase:{createClient:() => db}}});
  Object.assign(app,{profile:{id:'actor',role,full_name:'Stored profile'},user:{id:'actor'},currentShell:'app',
    subscription:{status:'active',subscription_plan:'paid'},async loadTenantData(){},async loadUnitDetail(){}});
  const lease = {id:'lease',tenant_id:'tenant',unit_id:'unit',landlord_id:'owner',status:'active'};
  const active = {id:'current',unit_id:'unit',lease_id:'lease',tenant_id:'tenant',inspection_type:'move_in',
    revision_number:1,updated_at:'version1',status:'completed',tenant_signed_at:null};
  const earlier = {...active,id:'earlier',lease_id:'old-lease',tenant_id:'old-tenant'};
  const revision = {...active,id:'revision',revision_number:2,revises_inspection_id:active.id};
  const unit = app.propertyUnit, tenant = app.tenant;
  Object.assign(unit,{selectedUnit:{id:'unit'},currentLease:lease,inspections:[earlier,active]});
  Object.assign(tenant,{tenantRow:{full_name:'Stored tenant'},activeLease:lease,leases:[lease],inspections:[active,revision]});
  const options = () => Array.from(app.inspectionComparisonOptions(unit.inspectionForm),row => row.id);
  return {app,db,calls,lease,active,earlier,revision,unit,tenant,options};
}

test('move-out defaults only to a move-in for the same unit, tenant and lease',() => {
  const {app,unit,active,options} = fixture('landlord');
  assert.ok(html.includes('inspection in inspectionComparisonOptions(propertyUnit.inspectionForm)'));
  unit.inspections.unshift({...active,id:'other-unit',unit_id:'other'},
    {...active,id:'other-lease',lease_id:'other'},{...active,id:'other-tenant',tenant_id:'other'});
  app.prepareInspection('move_out');
  assert.deepEqual(options(),['current']);
  assert.equal(unit.inspectionForm.comparedToInspectionId,'current');
  unit.inspections.pop();
  app.prepareInspection('move_out');
  assert.deepEqual(options(),[]);
  assert.equal(unit.inspectionForm.comparedToInspectionId,'');
});

test('a revision uses the original ended tenancy rather than a new occupant',() => {
  const {app,unit,active,earlier,options} = fixture('landlord');
  const draft = {...earlier,id:'draft',inspection_type:'move_out',status:'draft',revision_number:2,
    compared_to_inspection_id:earlier.id};
  unit.inspections.push(draft);
  app.editInspection(draft);
  assert.deepEqual(options(),[earlier.id]);
  assert.equal(unit.inspectionForm.comparedToInspectionId,earlier.id);
  app.editInspection({...draft,compared_to_inspection_id:active.id});
  assert.equal(unit.inspectionForm.comparedToInspectionId,'');
});

test('a stale comparison or a replaced tenancy blocks a save before any write',async () => {
  const {app,unit,calls,earlier,options} = fixture('landlord');
  app.prepareInspection('move_out');
  unit.inspectionForm.comparedToInspectionId = earlier.id;
  await app.saveInspection();
  assert.equal(calls.length,0);
  assert.equal(unit.inspectionForm.comparedToInspectionId,'');
  assert.match(unit.error,/same unit, lease and tenant/i);
  app.prepareInspection('move_out');
  unit.currentLease = {...unit.currentLease,id:'new-lease'};
  assert.deepEqual(options(),[]);
  await app.saveInspection();
  assert.equal(calls.length,0);
  assert.match(unit.error,/tenancy changed/i);
});

test('a valid move-out submits the current move-in or no comparison',async () => {
  const {app,unit,calls,active} = fixture('landlord');
  app.prepareInspection('move_out');
  await app.saveInspection();
  assert.equal(calls[0].args.p_compared_to_inspection_id,active.id);
  unit.inspections = [];
  app.prepareInspection('move_out');
  await app.saveInspection();
  assert.equal(calls[1].args.p_compared_to_inspection_id,null);
});

test('blank signatures never submit a profile or tenant name',async () => {
  const {app,tenant,active,calls} = fixture('tenant');
  app.toggleTenantInspection(active.id);
  for (const typed of ['', '  \t \n']) {
    tenant.inspectionSignatureName = typed;
    await app.signTenantInspection(active);
    assert.match(tenant.error,/type your full name/i);
  }
  assert.equal(calls.length,0);
});

test('signing requires the selected report, its reviewed version and fresh input',async () => {
  const {app,tenant,active,revision,calls} = fixture('tenant');
  app.toggleTenantInspection(active.id);
  tenant.inspectionSignatureName = 'Typed for first';
  await app.signTenantInspection(revision);
  await app.signTenantInspection({...active,updated_at:'obsolete'});
  assert.equal(calls.length,0);
  app.toggleTenantInspection(revision.id);
  assert.equal(tenant.inspectionSignatureName,'');
  await app.signTenantInspection(revision);
  assert.equal(calls.length,0);
  tenant.inspectionSignatureName = ' Typed again ';
  await app.signTenantInspection(revision);
  assert.equal(tenant.inspectionSignatureName,'');
  assert.equal(calls.length,1);
  assert.equal(calls[0].name,'sign_inspection_version');
  assert.deepEqual({...calls[0].args},{p_expected_updated_at:revision.updated_at,p_inspection_id:revision.id,p_signature_name:'Typed again'});
});

test('following previous-version links and closing a review both clear input',() => {
  const {app,tenant,active,revision} = fixture('tenant');
  assert.ok(html.includes('@click="toggleTenantInspection(inspection.revises_inspection_id)"'));
  assert.ok(html.includes('x-if="tenant.expandedInspectionId === inspection.id && !inspection.tenant_signed_at'));
  app.toggleTenantInspection(revision.id);
  tenant.inspectionSignatureName = 'Revision';
  app.toggleTenantInspection(revision.revises_inspection_id);
  assert.equal(tenant.expandedInspectionId,active.id);
  assert.equal(tenant.inspectionSignatureName,'');
  tenant.inspectionSignatureName = 'Review';
  app.toggleTenantInspection(active.id);
  assert.equal(tenant.expandedInspectionId,null);
  assert.equal(tenant.inspectionSignatureName,'');
});

for (const [label,update] of [
  ['content or evidence changed',row => [{...row,updated_at:'version2'}]],
  ['revision changed',row => [{...row,revision_number:2}]],
  ['report already signed',row => [{...row,tenant_signed_at:'now'}]],
  ['report disappeared',() => []]
]) {
  test('a same-lease refresh clears the name when '+label,async () => {
    const {app,tenant,active,lease,calls} = fixture('tenant');
    const refresh = inspections => app.applyTenantLease({activeLease:lease,leases:[lease],inspections});
    app.toggleTenantInspection(active.id);
    tenant.inspectionSignatureName = 'Name';
    refresh([{...active}]);
    assert.equal(tenant.inspectionSignatureName,'Name');
    refresh(update(active));
    assert.equal(tenant.inspectionSignatureName,'');
    assert.equal(tenant.expandedInspectionId,null);
    await app.signTenantInspection(active);
    assert.equal(calls.length,0);
  });
}

test('a pending signature cannot send twice or consume the next report’s input',async () => {
  const {app,tenant,active,revision,db} = fixture('tenant');
  const pending = Promise.withResolvers();
  let requests = 0;
  db.rpc = () => { requests++; return pending.promise; };
  app.toggleTenantInspection(active.id);
  tenant.inspectionSignatureName = 'First';
  const first = app.signTenantInspection(active);
  await app.signTenantInspection(active);
  app.toggleTenantInspection(revision.id);
  tenant.inspectionSignatureName = 'Second';
  pending.resolve({});
  await first;
  assert.equal(requests,1);
  assert.equal(tenant.inspectionSignatureName,'Second');
});

test('inspection appointments round trip through local midnight and date-only history stays untimed', async t => {
  const zone = process.env.TZ;
  t.after(() => { if (zone === undefined) delete process.env.TZ; else process.env.TZ = zone; });
  for (const [tz, local, instant] of [
    ['Africa/Johannesburg','2027-01-12T00:30','2027-01-11T22:30:00.000Z'],
    ['Asia/Kuala_Lumpur','2027-01-12T14:30','2027-01-12T06:30:00.000Z'],
    ['America/New_York','2027-01-12T23:30','2027-01-13T04:30:00.000Z']
  ]) {
    process.env.TZ = tz;
    const {app,unit,calls,active} = fixture('landlord');
    app.prepareInspection();
    unit.inspectionForm.scheduledFor = local;
    await app.saveInspection();
    assert.equal(calls[0].args.p_scheduled_for,instant);
    assert.equal(calls[0].args.p_scheduled_date,'2027-01-12');
    app.editInspection({...active,scheduled_at:instant,scheduled_for:'2027-01-12'});
    assert.equal(unit.inspectionForm.scheduledFor,local);
    unit.inspectionForm.scheduledFor = '';
    await app.saveInspection();
    assert.equal(calls[1].args.p_scheduled_for,null);
    assert.equal(calls[1].args.p_scheduled_date,null);
    for (const value of ['2027-01-12','2027-01-12T00:00:00+00:00','2027-01-11T16:00:00-08:00','2027-01-12T00:00:00+08:00']) {
      const legacy = {...active,scheduled_for:value};
      app.editInspection(legacy);
      assert.equal(unit.inspectionForm.scheduledFor,'');
      assert.equal(unit.inspectionForm.scheduledDateOnly,'2027-01-12');
      assert.equal(app.inspectionAppointmentLabel(legacy),app.formatDate(new Date(2027,0,12)));
      await app.saveInspection();
      assert.equal(calls.at(-1).args.p_scheduled_for,null);
      assert.equal(calls.at(-1).args.p_scheduled_date,'2027-01-12');
    }
  }
});

test('a repeated local hour keeps the original instant and a skipped hour cannot silently shift', async t => {
  const zone = process.env.TZ;
  t.after(() => { if (zone === undefined) delete process.env.TZ; else process.env.TZ = zone; });
  process.env.TZ = 'America/New_York';
  const {app,unit,calls,active} = fixture('landlord');
  const later = '2027-11-07T06:30:00.000Z';
  app.editInspection({...active,scheduled_for:'2027-11-07',scheduled_at:later});
  assert.equal(unit.inspectionForm.scheduledFor,'2027-11-07T01:30');
  await app.saveInspection();
  assert.equal(calls[0].args.p_scheduled_for,later);
  app.prepareInspection();
  unit.inspectionForm.scheduledFor = '2027-03-14T02:30';
  await app.saveInspection();
  assert.equal(calls.length,1);
  assert.match(unit.error,/valid appointment time/);
});
