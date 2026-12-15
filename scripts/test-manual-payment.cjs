// Exercise Log Payment Manually with synthetic leases and intercepted payment writes.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');
const period = (lease_id, charged, month = '2020-01-01') => ({
  lease_id, charged, period_start:month, due_date:month, verified_paid:0, submitted:0
});
const proof = name => ({name, type:'application/pdf', size:105});

function fixture(staff = false) {
  const writes = [], uploads = [];
  const db = {
    from(table) { assert.equal(table,'payments'); return this; },
    insert(row) { writes.push(row); return this; },
    select(columns) { this.columns = columns; return this; },
    async limit() {
      const {lease_id} = writes.at(-1);
      return {data:[{id:'receipt', lease_id}]};
    }
  };
  const app = client.runInNewContext({window:{supabase:{createClient:() => db}}});
  app.profile = staff ? {id:'manager', role:'staff', staff_type:'freelancer', landlord_id:'owner'}
    : {id:'owner', role:'landlord'};
  app.user = {id:app.profile.id};
  app.$refs = {};
  Object.assign(app.permissions,{all_properties:true,can_view_payments:true, can_verify_payments:true});
  app.payments.leases = ['A','B'].map(id => ({
    id, landlord_id:'owner', status:'active', tenant_id:'tenant-'+id, unit_id:'unit-'+id
  }));
  app.loadPaymentsData = app.loadDashboardData = async () => {};
  app.rentPeriods = async (_,id) => [period(id,id === 'A' ? 500 : 700)];
  app.attachPaymentRecordProof = async (row,file,owner) => uploads.push([row.id,file,owner]);
  app.openManualPaymentModal();
  function choose(id) {
    app.payments.manualForm.leaseId = id;
    return app.handleManualPaymentLeaseChange();
  }
  function pick(name) {
    const input = {value:name, files:[proof(name)], isConnected:true};
    app.$refs.manualPaymentProofInput = input;
    app.handleImageSelection({target:input},'manualPayment','proofFile');
    assert.equal(app.payments.manualForm.proofFile, input.files[0]);
    return input;
  }
  return {app, db, choose, pick, writes, uploads};
}

test('switching the manual payment lease clears every old field and saves B without A’s proof',async () => {
  const {app,choose,pick,writes,uploads} = fixture();
  await choose('A');
  const form = app.payments.manualForm;
  Object.assign(form,{notes:'A only', amount:45, date:'2010-11-12', method:'bank_transfer',
    rentPeriodKey:'other', historicalMonth:'2010-10', otherDescription:'A key'});
  const input = pick('A.pdf');
  const loading = choose('B');
  assert.equal(input.value,'');
  assert.equal(form.proofFile,null);
  assert.deepEqual([form.notes,form.historicalMonth,form.otherDescription],['','','']);
  await loading;
  assert.deepEqual([form.date,form.method,form.amount],[app.toIsoDate(new Date()),'cash',700]);
  await app.logManualPayment();
  assert.equal(writes.length,1);
  const row = writes[0];
  assert.deepEqual([row.lease_id,row.notes,row.amount_paid,row.payment_purpose],['B',null,700,'rent']);
  assert.deepEqual(uploads,[]);
});

test('refreshing the selected lease keeps its note and proof, clearing the choice discards both',async () => {
  const {app,choose,pick} = fixture();
  await choose('A');
  const form = app.payments.manualForm;
  form.notes = 'A only';
  const input = pick('A.pdf');
  await choose('A');
  assert.equal(form.notes,'A only');
  assert.equal(form.proofFile,input.files[0]);
  await choose('');
  assert.equal(input.value,'');
  assert.equal(form.proofFile,null);
  await choose('A');
  assert.equal(form.notes,'');
  assert.equal(form.proofFile,null);
});

test('a late A schedule cannot replace new A edits after switching A to B to A',async () => {
  const {app,choose,pick} = fixture();
  const late = Promise.withResolvers();
  app.rentPeriods = () => late.promise;
  const first = choose('A');
  app.rentPeriods = async (_,id) => [period(id,350)];
  await choose('B');
  await choose('A');
  const form = app.payments.manualForm;
  form.notes = 'new A';
  const input = pick('new-A.pdf');
  late.resolve([period('A',999)]);
  await first;
  assert.equal(form.rentSchedule.rows[0].charged,350);
  assert.equal(form.notes,'new A');
  assert.equal(form.proofFile,input.files[0]);
});

test('cancel and reopen detach the original picker and only the fresh proof goes to B',async () => {
  const {app,choose,pick,writes,uploads,db} = fixture(true);
  await choose('A');
  const old = pick('A.pdf');
  app.payments.manualForm.notes = 'old note';
  app.closePaymentModal();
  assert.equal(old.value,'');
  assert.equal(app.payments.manualForm.proofFile,null);
  old.isConnected = false;
  app.openManualPaymentModal();
  await choose('B');
  assert.equal(app.payments.manualForm.notes,'');
  const fresh = pick('B.pdf');
  app.handleImageSelection({target:old},'manualPayment','proofFile');
  app.payments.manualForm.notes = 'new note';
  await app.logManualPayment();
  assert.match(db.columns,/\blease_id\b/);
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].recorded_by,writes[0].lease_id,writes[0].notes],['manager','B','new note']);
  assert.deepEqual(uploads,[['receipt',fresh.files[0],'owner']]);
});

test('the pending shortcut uses the requested month and binds its proof to that lease',async () => {
  const {app,pick,writes,uploads} = fixture();
  app.rentPeriods = async (_,id) => [period(id,500),period(id,345,'2020-02-01')];
  await app.openManualPaymentForPending({leaseId:'B',periodStart:'2020-02-01'});
  const input = pick('pending.pdf');
  await app.logManualPayment();
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].lease_id,writes[0].rent_period_start,writes[0].amount_paid],['B','2020-02-01',345]);
  assert.deepEqual(uploads,[['receipt',input.files[0],'owner']]);
});

for (const [reason,change] of [
  ['lease changed without the change handler',app => { app.payments.manualForm.leaseId='B'; }],
  ['lease ended',app => { app.payments.leases[0].status='ended'; }],
  ['wrong owner',app => { app.payments.leases[0].landlord_id='another'; }],
  ['active landlord changed',app => { app.profile.landlord_id='another'; }],
  ['signed-in user changed',app => { app.user.id='someone-else'; }],
  ['verification revoked',app => { app.permissions.can_verify_payments=false; }]
]) {
  test('manual payment blocked before insert when '+reason,async () => {
    const {app,choose,pick,writes,uploads} = fixture(true);
    await choose('A');
    pick('A.pdf');
    // An "other" payment does not require a matching rent schedule.
    Object.assign(app.payments.manualForm,{rentPeriodKey:'other',otherDescription:'Key',amount:20});
    change(app);
    await app.logManualPayment();
    assert.deepEqual(writes,[]);
    assert.deepEqual(uploads,[]);
  });
}

test('a proof placed directly into the form without a lease selection event cannot be uploaded',async () => {
  const {app,choose,uploads} = fixture();
  await choose('B');
  app.payments.manualForm.proofFile = proof('unbound.pdf');
  await app.logManualPayment();
  assert.deepEqual(uploads,[]);
});

for (const [reason,change] of [
  ['returned payment belongs to B',(_,row) => { row.lease_id = 'B'; }],
  ['returned lease is missing',(_,row) => { delete row.lease_id; }],
  ['manager changed',app => { app.user.id = app.profile.id = 'another'; }],
  ['landlord changed',app => { app.profile.landlord_id = 'another'; }],
  ['verification revoked',app => { app.permissions.can_verify_payments = false; }]
]) {
  test('no proof upload after insert when '+reason,async () => {
    const {app,db,choose,pick,writes,uploads} = fixture(true);
    await choose('A');
    pick('A.pdf');
    const response = Promise.withResolvers();
    db.limit = () => response.promise;
    const pending = app.logManualPayment();
    assert.equal(writes.length,1);
    const row = {id:'receipt',lease_id:'A'};
    change(app,row);
    response.resolve({data:[row]});
    await pending;
    assert.deepEqual(uploads,[]);
  });
}

test('a rejected payment leaves the same lease, notes and proof available for retry',async () => {
  const {app,db,choose,pick,writes,uploads} = fixture();
  await choose('A');
  app.payments.manualForm.notes = 'A only';
  const input = pick('A.pdf');
  const success = db.limit;
  db.limit = async () => ({error:{message:'Payment rejected'}});
  await app.logManualPayment();
  assert.equal(app.payments.modal,'manual');
  assert.equal(app.payments.saving,false);
  assert.equal(app.payments.manualForm.proofFile,input.files[0]);
  assert.deepEqual(uploads,[]);
  db.limit = success;
  await app.logManualPayment();
  assert.deepEqual(writes.map(row => [row.lease_id,row.notes]),[['A','A only'],['A','A only']]);
  assert.deepEqual(uploads,[['receipt',input.files[0],'owner']]);
});

test('a change from the previous picker is ignored even before it is detached',async () => {
  const {app,choose,pick,uploads} = fixture();
  await choose('A');
  const id = app.payments.manualForm.draftId;
  const old = pick('A.pdf');
  await choose('B');
  const current = pick('B.pdf');
  app.handleImageSelection({target:old},'manualPayment','proofFile',id);
  await app.logManualPayment();
  assert.deepEqual(uploads,[['receipt',current.files[0],'owner']]);
});

test('an old payment response cannot upload a later proof or close a new draft',async () => {
  const {app,db,choose,pick,writes,uploads} = fixture();
  await choose('A');
  pick('A.pdf');
  const response = Promise.withResolvers();
  db.limit = () => response.promise;
  const pending = app.logManualPayment();
  await app.logManualPayment();
  assert.equal(writes.length,1);
  app.closePaymentModal();
  app.openManualPaymentModal();
  await choose('B');
  const fresh = pick('B.pdf');
  response.resolve({data:[{id:'receipt',lease_id:'A'}]});
  await pending;
  assert.deepEqual(uploads,[]);
  assert.equal(app.payments.modal,'manual');
  assert.equal(app.payments.manualForm.proofFile,fresh.files[0]);
});

test('a saved payment whose proof fails is closed and cannot be submitted again',async () => {
  const {app,choose,pick,writes} = fixture();
  await choose('A');
  pick('A.pdf');
  app.attachPaymentRecordProof = async () => { throw Error('Connection lost'); };
  await app.logManualPayment();
  assert.match(app.payments.error,/Payment saved, but proof upload failed/);
  assert.equal(app.payments.modal,'');
  await app.logManualPayment();
  assert.equal(writes.length,1);
});

test('a refresh keeps proof for the same tenant but discards it if the lease disappears or changes tenant',async () => {
  for (const disappear of [false,true]) {
    const {app,choose,pick} = fixture();
    await choose('A');
    const old = pick('A.pdf');
    app.payments.leases = app.payments.leases.map(row => ({...row}));
    app.clearMismatchedManualPayment();
    assert.equal(app.payments.manualForm.proofFile,old.files[0]);
    if (disappear) app.payments.leases.shift();
    else app.payments.leases[0].tenant_id = 'replacement';
    app.clearMismatchedManualPayment();
    assert.equal(old.value,'');
    assert.equal(app.payments.modal,'');
    assert.equal(app.payments.manualForm.proofFile,null);
  }
});

for (const role of ['staff','management_leader','management_staff']) {
  test(role+' direct entry needs the active owner, property, View and Verify grants',async () => {
    const {app,writes} = fixture(true);
    app.closePaymentModal();
    app.profile.role = role;
    const contract = {landlord_id:'owner',status:'approved',can_view_payments:true,can_verify_payments:true,
      property_ids:['property-A']};
    app.managementContext.activeLandlordId = 'owner';
    app.managementContext.relationships = [contract];
    Object.assign(app.permissions,{all_properties:false,property_ids:['property-A'],can_log_payments:true});
    for (const l of app.payments.leases) l.unit = {id:l.unit_id,property_id:'property-'+l.id};
    const [lease,other] = app.payments.leases;
    Object.assign(app.propertyUnit,{selectedUnit:lease.unit,currentLease:lease});
    const denied = async () => {
      await app.prepareUnitPayment();
      assert.notEqual(app.propertyUnit.detailMode,'payment');
      assert.equal(app.openManualPaymentModal(),false);
      await app.openManualPaymentForPending({leaseId:'A'});
      assert.equal(app.payments.modal,'');
      assert.equal(app.manualPaymentLeases().length,0);
      assert.deepEqual(writes,[]);
    };
    app.permissions.can_verify_payments = false;
    await denied();
    assert.equal(app.canReviewSubmission({lease},false),false);
    assert.equal(app.canReviewSubmission({lease},true),false);
    assert.equal(app.canRecordPartnerPayment(),true,'the partner fee permission is unchanged');
    app.permissions.can_verify_payments = true;
    app.permissions.can_view_payments = false;
    await denied();
    app.permissions.can_view_payments = true;
    if (role !== 'staff') {
      contract.can_verify_payments = false;
      await denied();
      contract.can_verify_payments = true;
      contract.landlord_id = 'another';
      await denied();
      contract.landlord_id = 'owner';
      contract.property_ids = [];
      await denied();
      contract.property_ids = ['property-B'];
      await denied();
      contract.property_ids = ['property-A','property-B'];
    }
    const privateUnit = {...lease,unit:null,paymentScope:app.paymentLeaseScope()};
    assert.equal(app.canCreditPaymentLease(privateUnit),true);
    assert.equal(app.canCreditPaymentLease({...privateUnit,paymentScope:null}),false);
    assert.equal(app.canCreditPaymentLease({...privateUnit,unit:other.unit}),false);
    assert.equal(app.canCreditPaymentLease({...privateUnit,landlord_id:'another'}),false);
    app.permissions.property_ids = ['property-B'];
    assert.equal(app.canCreditPaymentLease(privateUnit),false,'grant change requires a new scoped read');
    app.permissions.property_ids = ['property-A'];
    assert.equal(app.canVerifyPayments(other.unit),false);
    assert.deepEqual(Array.from(app.manualPaymentLeases(),l => l.id),['A']);
    await app.openManualPaymentForPending({leaseId:'B'});
    assert.equal(app.payments.modal,'');
    await app.openManualPaymentForPending({leaseId:'A'});
    assert.equal(app.payments.modal,'manual');
    await app.prepareUnitPayment();
    assert.equal(app.propertyUnit.detailMode,'payment');
    if (role === 'management_staff') contract.can_verify_payments = false;
    else app.permissions.property_ids = [];
    await app.logPaymentForSelectedUnit();
    await app.logManualPayment();
    assert.deepEqual(writes,[],'removing permission blocks both open forms');
  });
}
