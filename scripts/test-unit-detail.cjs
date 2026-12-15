// Exercise the real Unit Detail loaders with deterministic, synthetic responses.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');
const collections = ['payments','maintenance','assignedStaff','inspections','inspectionFiles'];

function fixture() {
  const calls = [], gates = [], counts = new Map();
  function delay(table) {
    const started = Promise.withResolvers(), response = Promise.withResolvers();
    gates.push({table,started,response});
    return {started:started.promise,release:response.resolve};
  }
  async function read(table, filters) {
    const inspection = filters.inspection_id?.[0];
    const unit = filters.unit_id ?? filters.lease_id?.slice(-1) ?? inspection?.split('-')[1];
    assert.ok(['A','B','C'].includes(unit), 'Request missing a unit, lease or inspection filter');
    calls.push([table,unit]);
    const key = table+unit;
    counts.set(key,(counts.get(key) || 0)+1);
    const tag = inspection?.slice('inspection-'.length) ?? unit+'-'+counts.get(key);
    const link = {unit_id:unit,lease_id:'lease-'+unit,tenant_id:'tenant-'+unit,
      property_id:'house',landlord_id:'owner'};
    const rows = {
      payments:{id:'payment-'+tag,lease_id:link.lease_id,amount_paid:100},
      maintenance_requests:{...link,id:'repair-'+tag,description:'Repair '+tag},
      unit_assigned_staff:{profile_id:'staff-'+tag,assignment_type:'Landlord staff',full_name:'Staff '+tag},
      property_inspections:{...link,id:'inspection-'+tag,status:'completed'},
      inspection_files:{...link,id:'file-'+tag,inspection_id:inspection,object_path:'owner/'+inspection+'/file.pdf'}
    };
    const index = gates.findIndex(g => g.table === table);
    if (index >= 0) {
      const [gate] = gates.splice(index,1);
      gate.started.resolve();
      const error = await gate.response.promise;
      if (error) return {data:null,error:{message:error}};
    }
    return {data:[rows[table]],error:null};
  }
  const db = {
    rpc(name,params) { return read(name,{unit_id:params.p_unit_id}); },
    from(table) {
      const filters = {};
      return {
        select() { return this; }, order() { return this; }, is() { return this; },
        eq(k,v) { filters[k]=v; return this; }, in(k,v) { return this.eq(k,v); },
        then(resolve,reject) { return read(table,filters).then(resolve,reject); }
      };
    }
  };
  const app = client.runInNewContext({window:{supabase:{createClient:() => db}}});
  Object.assign(app,{profile:{id:'owner',role:'landlord'},user:{id:'owner'},currentPage:'properties',
    subscription:{status:'active',subscription_plan:'paid'}, $refs:{}});
  const state = app.propertyUnit;
  state.selectedPropertyId = 'house';
  state.properties = [{id:'house',landlord_id:'owner'}];
  state.units = ['A','B','C'].map(id => ({id,property_id:'house',unit_number:id,status:id==='C'?'vacant':'occupied'}));
  state.leases = ['A','B'].map(id => ({id:'lease-'+id,unit_id:id,landlord_id:'owner',tenant_id:'tenant-'+id,status:'active'}));
  const open = id => app.viewUnit(state.units.find(u => u.id===id));
  return {app,state,calls,delay,open,db};
}

function assertRecords(state,id,revision=1) {
  const tag = id+'-'+revision;
  assert.equal(state.selectedUnit.id,id);
  assert.equal(state.currentLease?.id,'lease-'+id);
  assert.deepEqual(collections.map(k => state[k].map(r => r.id || r.profile_id).join()),
    ['payment','repair','staff','inspection','file'].map(kind => kind+'-'+tag));
  assert.equal(state.inspectionFiles[0].inspection_id,state.inspections[0].id);
}
function assertEmpty(state) {
  for (const key of collections) assert.equal(state[key].length,0,key);
}

for (const stage of ['property_inspections','inspection_files']) {
  for (const message of ['', 'Old response failed']) {
    test('unit B ignores delayed '+stage+(message ? ' errors' : ' rows')+' from A',async () => {
      const {state,open,delay,calls} = fixture();
      const gate = delay(stage), first = open('A');
      await gate.started;
      await open('B');
      assertRecords(state,'B');
      gate.release(message);
      await first;
      assertRecords(state,'B');
      assert.equal(state.error,'');
      if (stage === 'property_inspections') {
        assert.ok(!calls.some(([name,id]) => name==='inspection_files' && id==='A'));
      }
    });
  }
}

test('old details and open records clear immediately on switching units',async () => {
  const {app,state,open,delay} = fixture();
  await open('A');
  app.viewUnitMaintenanceRequest(state.maintenance[0]);
  state.selectedInspection = state.inspections[0];
  const gate = delay('maintenance_requests'), second = open('B');
  await gate.started;
  assertEmpty(state);
  assert.equal(state.selectedMaintenanceRequest,null);
  assert.equal(state.selectedInspection,null);
  gate.release();
  await second;
  assertRecords(state,'B');
});

for (const revisit of [false,true]) {
  test(revisit ? 'A to B to A uses the second A response' : 'the latest refresh wins on the same unit',async () => {
    const {app,state,open,delay} = fixture();
    const gate = delay('payments'), first = open('A');
    await gate.started;
    if (revisit) { await open('B'); await open('A'); }
    else await app.loadUnitDetail(state.selectedUnit);
    gate.release();
    await first;
    assertRecords(state,'A',2);
  });
}

for (const [event,change] of [
  ['selection lost',(app,s) => { s.selectedUnit=null; }],
  ['property closed',app => app.closePropertyUnits()],
  ['account changed',app => { app.user.id = app.profile.id = 'next'; }],
  ['landlord changed',app => { app.profile.landlord_id = 'next'; }],
  ['unit access revoked',app => { app.permissions.can_view_units=false; }]
]) {
  test('unit responses are discarded after '+event,async () => {
    const {app,state,open,delay} = fixture();
    app.user.id = 'manager';
    app.profile = {id:'manager',role:'staff',staff_type:'freelancer',landlord_id:'owner'};
    Object.assign(app.permissions,{can_view_properties:true,can_view_units:true,can_view_payments:true});
    const gate = delay('maintenance_requests'), first = open('A');
    await gate.started;
    change(app,state);
    gate.release();
    await first;
    assertEmpty(state);
  });
}

test('a vacant unit gets its own records and no prior rent or payment query',async () => {
  const {state,open,calls} = fixture();
  await open('A');
  await open('C');
  assert.equal(state.currentLease,null);
  assert.equal(state.payments.length,0);
  assert.ok(!calls.some(([table,id]) => table==='payments' && id==='C'));
  assert.equal(state.maintenance[0].unit_id,'C');
  assert.equal(state.inspectionFiles[0].unit_id,'C');
});

test('unit-only staff cannot fetch payments or assigned staff',async () => {
  const {app,state,open,calls} = fixture();
  app.profile = {id:'staff',role:'staff',staff_type:'landlord',landlord_id:'owner'};
  app.user.id = 'staff';
  Object.assign(app.permissions,{can_view_properties:true,can_view_units:true});
  await open('A');
  assert.equal(state.selectedUnit.id,'A');
  assert.ok(!calls.some(([table]) => table==='payments' || table==='unit_assigned_staff'));
  assert.equal(state.payments.length,0);
  assert.equal(state.assignedStaff.length,0);
});

test('restoring a background refresh cannot select A after B opened',async () => {
  const {app,state,open} = fixture();
  await open('A');
  const previous = app.captureViewState();
  await open('B');
  app.restoreViewState(previous);
  assertRecords(state,'B');
});

test('restoring a background refresh cannot reopen a closed property',async () => {
  const {app,state,open} = fixture();
  await open('A');
  const previous = app.captureViewState();
  app.closePropertyUnits();
  app.restoreViewState(previous);
  assert.equal(state.selectedUnit,null);
  assert.equal(state.selectedPropertyId,'');
});

test('old A error cannot replace a current B error',async () => {
  const {state,open,delay} = fixture();
  const firstGate = delay('payments'), first = open('A');
  await firstGate.started;
  const secondGate = delay('payments'), second = open('B');
  await secondGate.started;
  secondGate.release('Second error');
  await second;
  assert.ok(state.error);
  const feedback = state.error;
  firstGate.release('First error');
  await first;
  assert.equal(state.error,feedback);
});

test('A staff member loses payment access during a read',async () => {
  const {app,state,open,delay} = fixture();
  app.user.id = 'manager';
  app.profile = {id:'manager',role:'staff',landlord_id:'owner'};
  Object.assign(app.permissions,{can_view_properties:true,can_view_units:true,can_view_payments:true});
  const gate = delay('payments'), first = open('A');
  await gate.started;
  app.permissions.can_view_payments=false;
  gate.release();
  await first;
  assert.equal(state.payments.length,0);
});

test('opening a different property clears the original unit before any response arrives',async () => {
  const {app,state,open} = fixture();
  await open('A');
  app.openPropertyUnits('other-house');
  assert.equal(state.selectedUnit,null);
  assertEmpty(state);
});

test('a stale direct load for A cannot unseat B’s current lease',async () => {
  const {app,state,open} = fixture();
  await open('B');
  await app.loadUnitDetail(state.units[0]);
  assertRecords(state,'B');
});

for (const action of ['createInspectionRevision','lockInspection']) {
  test('a late '+action+' on unit A cannot reload B or replace its draft',async () => {
    const {app,state,open,db} = fixture();
    await open('A');
    const signed = Object.assign(state.inspections[0],{tenant_signed_at:'2026-01-05T12:00:00Z'});
    const rpc = db.rpc, response = Promise.withResolvers();
    const expected = action === 'lockInspection' ? 'lock_property_inspection' : 'create_inspection_revision';
    const writes = [];
    db.rpc = (name,args) => {
      if (name !== expected) return rpc(name,args);
      writes.push(args.p_original_id || args.p_inspection_id);
      return response.promise;
    };
    const pending = app[action](signed);
    assert.deepEqual(writes,[signed.id]);
    await open('B');
    app.prepareInspection();
    const draft = state.inspectionForm;
    const message = app.successMessage;
    response.resolve({data:[{...signed,id:'revision-A',status:'draft',tenant_signed_at:null}]});
    await pending;
    assertRecords(state,'B');
    assert.equal(state.inspectionForm,draft);
    assert.equal(state.detailMode,'inspection');
    assert.equal(app.successMessage,message);
    assert.equal(state.error,'');
    assert.equal(state.saving,false);
  });
}

for (const stage of ['record','upload']) {
  test('switching units during inspection '+stage+' preserves A’s evidence and B’s new form',async () => {
    const {app,state,open,db} = fixture();
    await open('A');
    app.prepareInspection();
    const file = {name:'A.jpg',type:'image/jpeg',size:200};
    Object.assign(state.inspectionForm,{evidenceFile:file,evidenceCaption:'A photo',evidenceRoomName:'A kitchen'});
    const saved = {...state.inspections[0],id:'saved-A',updated_at:'2026-01-02T12:00:00Z',status:'draft'};
    const rpc = db.rpc, writes = [], uploads = [], registrations = [];
    const started = Promise.withResolvers(), release = Promise.withResolvers();
    async function pause(phase) {
      if (stage === phase) { started.resolve(); await release.promise; }
    }
    db.rpc = async (name,args) => {
      if (name === 'save_inspection_version') {
        writes.push([args.p_unit_id,args.p_status]);
        await pause('record');
        return {data:[saved]};
      }
      if (name === 'register_inspection_version_file') {
        registrations.push([args.p_inspection_id,args.p_caption,args.p_room_name,args.p_file_kind]);
        return {data:[{...saved,updated_at:'2026-01-02T12:00:01Z'}]};
      }
      return rpc(name,args);
    };
    app.uploadPrivateFile = async (bucket,owner,id,selected) => {
      uploads.push([owner,id,selected]);
      await pause('upload');
      return owner+'/'+id+'/A.jpg';
    };
    const pending = app.saveInspection();
    await started.promise;
    await open('B');
    app.prepareInspection();
    const draft = state.inspectionForm;
    const other = {name:'B.pdf',type:'application/pdf',size:300};
    Object.assign(draft,{evidenceFile:other,evidenceCaption:'B document',evidenceRoomName:'B bedroom',evidenceKind:'document'});
    const message = app.successMessage;
    release.resolve();
    await pending;
    assert.deepEqual(uploads,[['owner','saved-A',file]]);
    assert.deepEqual(registrations,[['saved-A','A photo','A kitchen','photo']]);
    assert.deepEqual(writes,[['A','draft'],['A','completed']]);
    assertRecords(state,'B');
    assert.equal(state.inspectionForm,draft);
    assert.equal(draft.evidenceFile,other);
    assert.equal(state.detailMode,'inspection');
    assert.equal(app.successMessage,message);
    assert.equal(state.error,'');
    assert.equal(state.saving,false);
  });
}

test('a slower property refresh cannot remove a unit from the newer result',async () => {
  const {app,state,open,db} = fixture();
  await open('A');
  const from = db.from, started = Promise.withResolvers(), release = Promise.withResolvers();
  const {units,leases,properties} = state;
  let first = true;
  db.from = table => {
    if (!['units','leases','properties','tenants'].includes(table)) return from(table);
    return {
      select() { return this; }, is() { return this; }, order() { return this; },
      async then(resolve) {
        if (table === 'units' && first) {
          first = false;
          started.resolve();
          await release.promise;
          resolve({data:[]});
        } else resolve({data:({units,leases,properties,tenants:[]})[table]});
      }
    };
  };
  const old = app.loadPropertyUnitData();
  await started.promise;
  await app.loadPropertyUnitData();
  assertRecords(state,'A',2);
  release.resolve();
  await old;
  assertRecords(state,'A',2);
  assert.equal(state.loading,false);
});

for (const action of ['createInspectionRevision','lockInspection']) {
  test('switching during '+action+' refresh keeps B open',async () => {
    const {app,state,open,db,delay} = fixture();
    await open('A');
    const original = Object.assign(state.inspections[0],{tenant_signed_at:'2026-01-05T12:00:00Z'});
    const rpc = db.rpc;
    db.rpc = async (name,args) => name==='unit_assigned_staff' ? rpc(name,args) : {
      data:[{...original,id:'revision-A',status:'draft',tenant_signed_at:null}]
    };
    const gate = delay('payments');
    const pending = app[action](original);
    await gate.started;
    await open('B');
    app.prepareInspection();
    const draft = state.inspectionForm, message = app.successMessage;
    gate.release();
    await pending;
    assert.equal(state.inspectionForm,draft);
    assert.equal(app.successMessage,message);
    assertRecords(state,'B');
  });
}

for (const stage of ['draft','upload','registration']) {
  test('a change of account during inspection '+stage+' prevents subsequent writes',async () => {
    const {app,state,open,db} = fixture();
    await open('A');
    app.prepareInspection();
    state.inspectionForm.evidenceFile = {name:'A.jpg',type:'image/jpeg',size:200};
    const saved = {...state.inspections[0],id:'saved-A',updated_at:'2026-01-02T12:00:00Z',status:'draft'};
    const started = Promise.withResolvers(), release = Promise.withResolvers();
    const rpc = db.rpc, writes = [];
    async function step(name) {
      writes.push(name);
      if (stage===name) { started.resolve(); await release.promise; }
    }
    db.rpc = async (name,args) => {
      if (name==='save_inspection_version') await step(args.p_status);
      else if (name==='register_inspection_version_file') await step('registration');
      else return rpc(name,args);
      return {data:[saved]};
    };
    app.uploadPrivateFile = async () => { await step('upload'); return 'owner/saved-A/A.jpg'; };
    const pending = app.saveInspection();
    await started.promise;
    app.user.id = app.profile.id = 'changed';
    const prior = [...writes];
    release.resolve();
    await pending;
    assert.deepEqual(writes,prior);
  });
}

test('a same-unit refresh can finish first without cancelling an inspection revision',async () => {
  const {app,state,open,db,delay} = fixture();
  await open('A');
  const signed = {...state.inspections[0],tenant_signed_at:'2026-01-05T12:00:00Z'};
  const rpc = db.rpc;
  db.rpc = (name,args) => name==='create_inspection_revision'
    ? {data:[{...signed,id:'revision-A',status:'draft',tenant_signed_at:null}]}
    : rpc(name,args);
  const gate = delay('inspection_files'), pending = app.createInspectionRevision(signed);
  await gate.started;
  await app.loadUnitDetail(state.selectedUnit);
  gate.release();
  await pending;
  assertRecords(state,'A',3);
  assert.equal(state.detailMode,'inspection');
  assert.equal(state.inspectionForm.id,'revision-A');
});
for (const revisit of [false,true]) {
  test(revisit ? 'reopening A cancels its earlier assignment request' : 'a same-unit refresh preserves the assignment request',async () => {
    const {app,state,open,delay} = fixture();
    const gate = delay('property_inspections');
    const pending = app.prepareAssignTenant(state.units[0]);
    await gate.started;
    if (revisit) { await open('B'); await open('A'); }
    else await app.loadUnitDetail(state.selectedUnit);
    gate.release();
    await pending;
    assertRecords(state,'A',2);
    assert.equal(state.detailMode,revisit ? '' : 'assign');
    if (!revisit) {
      assert.equal(state.assignForm.unitId,'A');
      assert.equal(state.assignForm.expectedLeaseId,'lease-A');
    }
  });
}
