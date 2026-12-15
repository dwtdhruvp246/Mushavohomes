// Use the actual unit payment form with synthetic accounts and intercepted writes.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {webcrypto} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');
const lost = {error:{message:'Network error',code:''},status:0};
const ok = row => ({data:row ? [row] : [],error:null});

async function fixture(storage = new Map(),receipt = null) {
  const writes = [], reads = [], uploads = [];
  const db = {
    write:ok, read:() => ok(receipt),
    from(table) {
      assert.equal(table,'payments');
      const filters = {};
      let row;
      return {
        insert(payload) { row = {...payload}; return this; },
        select() { return this; },
        eq(k,v) { filters[k] = v; return this; },
        async limit() {
          if (row) {
            writes.push(row);
            return db.write(row);
          }
          reads.push(filters);
          return db.read(filters);
        }
      };
    }
  };
  const sessionStorage = {
    getItem:key => storage.get(key) ?? null, setItem:(key,value) => storage.set(key,String(value)),
    removeItem:key => storage.delete(key)
  };
  const app = client.runInNewContext({window:{supabase:{createClient:() => db},crypto:webcrypto,sessionStorage}});
  app.user = {id:'owner'};
  app.profile = {id:'owner',role:'landlord'};
  app.$refs = {unitPaymentProofInput:{value:''}};
  const state = app.propertyUnit;
  state.selectedUnit = {id:'unit',status:'occupied'};
  state.currentLease = {id:'lease',landlord_id:'owner',unit_id:'unit',tenant_id:'tenant',status:'active',
    monthly_rent:500,deposit_amount:250,deposit_paid:false,verified_deposit_total:0,pending_deposit_total:0};
  app.loadPropertyUnitData = app.loadDashboardData = async () => {};
  app.rentPeriods = async () => [{lease_id:'lease',period_start:'2025-01-01',due_date:'2025-01-01',
    charged:500,verified_paid:0,submitted:0}];
  app.attachPaymentRecordProof = async (row,file,owner) => uploads.push([row.id,file,owner]);
  await app.prepareUnitPayment();
  const form = state.paymentForm;
  if (!receipt) {
    assert.equal(form.amount,500);
    form.amount = 100;
  }
  const pick = () => {
    const input = app.$refs.unitPaymentProofInput;
    input.files = [{name:'rent.pdf',type:'application/pdf',size:128}];
    app.handleImageSelection({target:input},'unitPayment','proofFile');
    assert.equal(form.proofFile,input.files[0]);
    return input.files[0];
  };
  return {app,state,form,db,writes,reads,uploads,pick,save:() => app.logPaymentForSelectedUnit()};
}


test('rapid unit payments stay locked through insert, proof and a late submit',async () => {
  const {app,state,form,db,writes,pick,save} = await fixture();
  const insert = Promise.withResolvers(), proof = Promise.withResolvers();
  db.write = () => insert.promise;
  const file = pick(), uploads = [];
  app.attachPaymentRecordProof = async (row,file,owner) => {
    uploads.push([row.id,file,owner]);
    await proof.promise;
  };
  const first = save(), second = save();
  await app.prepareUnitPayment();
  assert.ok(state.paymentForm === form);
  assert.equal(writes.length,1);
  insert.resolve(ok(writes[0]));
  await new Promise(setImmediate);
  assert.deepEqual(uploads,[[writes[0].id,file,'owner']]);
  const duringProof = save();
  proof.resolve();
  await Promise.all([first,second,duringProof]);
  assert.notEqual(state.detailMode,'payment');
  state.detailMode = 'payment'; // A stale refresh can restore a previous view.
  await save();
  assert.equal(writes.length,1);
  assert.equal(uploads.length,1);
});

test('a deliberate second partial payment of the same amount gets a fresh ID',async () => {
  const {app,state,writes,save} = await fixture();
  await save();
  await app.prepareUnitPayment();
  state.paymentForm.amount = 100;
  await save();
  assert.deepEqual(writes.map(r => r.amount_paid),[100,100]);
  assert.ok(writes.every(row => row.id));
  assert.notEqual(writes[0].id,writes[1].id);
});

for (const failure of ['lost response','duplicate key','empty response']) {
  test('unit payment recovers a saved receipt after '+failure,async () => {
    const {db,writes,reads,save,state,pick,uploads} = await fixture();
    const file = pick();
    db.write = () => failure === 'lost response' ? lost : failure === 'empty response' ? ok()
      : {error:{code:'23505',message:'duplicate key'},status:409};
    db.read = () => ok({...writes[0],amount_paid:'100.00'});
    await save();
    assert.equal(writes.length,1);
    assert.ok(writes[0].id);
    assert.equal(reads[0].id,writes[0].id);
    assert.deepEqual(uploads,[[writes[0].id,file,'owner']]);
    assert.notEqual(state.detailMode,'payment');
  });
}

test('an offline retry reuses the original payment ID and payload when no receipt was saved',async () => {
  const {db,writes,form,state,save} = await fixture();
  db.write = db.read = () => lost;
  form.notes = 'First installment';
  await save();
  assert.equal(state.detailMode,'payment');
  assert.ok(writes[0].id);
  db.write = ok;
  db.read = () => ok();
  form.amount = 300;
  form.notes = 'Later edit';
  await save();
  assert.equal(writes.length,2);
  assert.deepEqual(writes[1],writes[0]);
  assert.notEqual(state.detailMode,'payment');
});

for (const [field,value] of [['lease_id','different'],['recorded_by','different'],['amount_paid',200],
  ['id','different'],['proof_file_path','proof-already-stored.pdf']]) {
  test('recovery never attaches another proof if the saved row has a different '+field,async () => {
    const {db,writes,pick,save,reads,uploads} = await fixture();
    pick();
    db.write = () => lost;
    db.read = () => ok({...writes[0],[field]:value});
    await save();
    assert.equal(reads.length,1);
    assert.equal(writes.length,1);
    assert.deepEqual(uploads,[]);
  });
}

for (const [reason,change] of [
  ['account',app => {app.user.id = app.profile.id = 'other';}],
  ['lease',app => {app.propertyUnit.currentLease.id = 'other';}],
  ['unit',app => {app.propertyUnit.selectedUnit.id = 'other';}]
]) {
  test('changing the '+reason+' blocks submission of stale payment details',async () => {
    const {app,writes,save} = await fixture();
    change(app);
    await save();
    assert.deepEqual(writes,[]);
  });
}

test('a proof failure cannot reopen a saved payment',async () => {
  const {app,state,save,pick,writes} = await fixture();
  pick();
  let attempts = 0;
  app.attachPaymentRecordProof = async () => { attempts++; throw Error('Offline'); };
  await save();
  assert.equal(attempts,1);
  assert.notEqual(state.detailMode,'payment');
  await save();
  assert.equal(writes.length,1);
});

test('validation and database rejection allow correction without losing the payment purpose',async () => {
  const {db,save,form,state,writes} = await fixture();
  form.rentPeriodKey = 'other';
  await save();
  assert.equal(writes.length,0);
  form.otherDescription = 'Keys';
  db.write = () => ({error:{code:'23514',message:'Invalid amount'},status:400});
  await save();
  assert.equal(state.detailMode,'payment');
  form.amount = 25;
  db.write = ok;
  await save();
  assert.equal(writes.length,2);
  assert.deepEqual([writes[1].payment_purpose,writes[1].purpose_description,writes[1].amount_paid],['other','Keys',25]);
  assert.notEqual(state.detailMode,'payment');
});

test('a deposit stays separate from rent during recovery',async () => {
  const {app,state,form,db,save,writes} = await fixture();
  form.rentPeriodKey = 'deposit';
  app.syncPaymentPeriodAmount('unitPayment');
  db.write = () => lost;
  db.read = () => ok(writes[0]);
  await save();
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].payment_purpose,writes[0].amount_paid,writes[0].rent_period_start],['deposit',250,null]);
  assert.notEqual(state.detailMode,'payment');
});

test('a lost response plus reload restores one payment by ID and no private payment details', async () => {
  const storage = new Map();
  const {db,form,save,writes} = await fixture(storage);
  db.write = db.read = () => lost;
  form.notes = 'Private';
  await save();
  assert.deepEqual([...storage.values()],[writes[0].id]);
  const fresh = await fixture(storage,writes[0]);
  assert.equal(fresh.reads[0].id,writes[0].id);
  assert.notEqual(fresh.state.detailMode,'payment');
  assert.equal(fresh.writes.length,0);
  assert.equal(storage.size,0);
});
test('with no saved payment after reload the new form can replay the same ID', async () => {
  const storage = new Map();
  const {db,save,writes} = await fixture(storage);
  db.write = db.read = () => lost;
  await save();
  const fresh = await fixture(storage);
  assert.equal(fresh.reads[0].id,writes[0].id);
  await fresh.save();
  assert.equal(fresh.writes[0].id,writes[0].id);
  assert.equal(storage.size,0);
});
test('a lost response plus same-draft retry finds the committed row, posts once and attaches proof once', async () => {
  const {db,save,writes,uploads,pick,reads} = await fixture();
  db.write = db.read = () => lost;
  const file = pick();
  await save();
  db.read = () => ok(writes[0]);
  await save();
  assert.equal(writes.length,1);
  assert.equal(reads.length,2);
  assert.deepEqual(uploads,[[writes[0].id,file,'owner']]);
});
test('changing lease while saving blocks proof',async () => {
  const {db,state,pick,save,writes,uploads} = await fixture();
  const ack = Promise.withResolvers();
  db.write = () => ack.promise;
  pick();
  const pending = save();
  state.currentLease.id = 'other';
  ack.resolve(ok(writes[0]));
  await pending;
  assert.deepEqual(uploads,[]);
});
test('missing amount in recovery is not enough for proof',async () => {
  const {db,pick,save,writes,uploads} = await fixture();
  pick();
  db.write = () => lost;
  db.read = () => { const {amount_paid,...row} = writes[0]; return ok(row); };
  await save();
  assert.deepEqual(uploads,[]);
});

test('staff can record a unit payment only while verification access remains active',async () => {
  const {app,state,writes,save} = await fixture();
  app.user = {id:'staff'};
  app.profile = {id:'staff',role:'staff',staff_type:'landlord',landlord_id:'owner'};
  Object.assign(app.permissions,{all_properties:true,can_view_payments:true,can_verify_payments:true});
  await app.prepareUnitPayment();
  assert.equal(state.detailMode,'payment');
  state.paymentForm.amount = 100;
  await save();
  assert.deepEqual(writes.map(r => [r.recorded_by,r.lease_id,r.amount_paid]),[['staff','lease',100]]);
  await app.prepareUnitPayment();
  app.permissions.can_verify_payments = false;
  await save();
  assert.equal(writes.length,1);
});

test('a rejected retry can be corrected without abandoning the original payment ID',async () => {
  const {db,form,save,writes} = await fixture();
  db.write = db.read = () => lost;
  await save();
  db.read = () => ok();
  db.write = () => ({error:{code:'23514',message:'Rejected'},status:400});
  await save();
  assert.equal(form.attempt,null);
  form.amount = 50;
  db.write = ok;
  await save();
  assert.deepEqual(writes.map(row => row.amount_paid),[100,100,50]);
  assert.equal(new Set(writes.map(row => row.id)).size,1);
});
