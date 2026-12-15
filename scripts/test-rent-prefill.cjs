// Exercise all three real client forms without contacting a database or using customer records.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const lease = {id:'A', landlord_id:'fixture', unit_id:'unit-A', tenant_id:'tenant-A', status:'active', monthly_rent:950, deposit_amount:85, deposit_paid:false,
  verified_deposit_total:20, pending_deposit_total:15};
const row = {lease_id:'A', period_start:'2020-01-01', due_date:'2020-01-02', charged:'700.70', verified_paid:'300.25', submitted:'0'};
function fixture(rows = [row]) {
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window:{supabase:{createClient:() => ({})}}, sessionStorage:{setItem(){}}
  });
  Object.assign(app, {$refs:{}, profile:{id:'fixture',role:'landlord'}, currentPage:'tenant-payments', canVerifyPayments:() => true});
  app.propertyUnit.selectedUnit = {id:lease.unit_id};
  app.propertyUnit.currentLease = lease;
  app.tenant.activeLease = lease;
  app.payments.leases = [lease];
  app.rentPeriods = async (name,id) => {
    assert.equal(name, 'get_payment_form_rent_periods'); assert.equal(id, lease.id); return rows;
  };
  return app;
}
const scopes = {
  unitPayment: app => app.prepareUnitPayment(),
  manualPayment: app => {app.openManualPaymentModal(); app.payments.manualForm.leaseId = lease.id; return app.handleManualPaymentLeaseChange();},
  tenantPayment: app => app.resetTenantForms()
};
test('all three amount inputs remain editable; changing an explicitly selected period recalculates only its own form', () => {
  for (const [scope,model] of Object.entries({unitPayment:'propertyUnit.paymentForm',manualPayment:'payments.manualForm',tenantPayment:'tenant.paymentForm'})) {
    const input = [...html.matchAll(/<input\b[^>]*>/g)].map(m=>m[0]).find(t=>t.includes('x-model.number="'+model+'.amount"'));
    assert.ok(input && !/\b(?:disabled|readonly)\b/.test(input));
    const select = [...html.matchAll(/<select\b[^>]*>/g)].map(m=>m[0]).find(t=>t.includes('x-model="'+model+'.rentPeriodKey"'));
    assert.ok(select && select.includes("syncPaymentPeriodAmount('"+scope+"')"));
  }
});
for (const [scope,open] of Object.entries(scopes)) {
  test(scope + ': partially paid period uses its charge and checked allocations; user can enter a smaller payment', async () => {
    const app = fixture(); await open(app);
    const f = app.paymentPeriodForm(scope);
    assert.equal(f.rentPeriodKey, row.period_start);
    assert.equal(f.amount, 400.45);
    f.amount = 80;
    const payload = app.paymentPeriodPayload(scope);
    assert.equal(payload.start, row.period_start); assert.equal(payload.end,'2020-01-31');
    assert.equal(payload.purpose, 'rent'); assert.equal(f.amount,80);
  });
  test(scope + ': proof is visible but never counts as paid; special purposes remain independently editable', async () => {
    const app = fixture([{...row,submitted:400.45}]); await open(app);
    const f = app.paymentPeriodForm(scope);
    assert.equal(f.rentPeriodKey,''); assert.match(app.paymentRentNote(scope),/awaiting review/);
    f.rentPeriodKey = row.period_start; app.syncPaymentPeriodAmount(scope);
    assert.equal(f.amount,400.45); assert.match(app.paymentRentNote(scope),/not a verified payment/);
    f.rentPeriodKey = 'deposit'; app.syncPaymentPeriodAmount(scope);
    assert.equal(app.paymentPeriodPayload(scope).purpose,'deposit');
    assert.equal(app.leaseDepositState(lease).due,65, 'pending proof must not reduce the verified deposit debt');
    assert.equal(f.amount,50, 'only the still-unsubmitted deposit is suggested');
    f.rentPeriodKey = 'other'; app.syncPaymentPeriodAmount(scope); f.otherDescription = 'Repairs';
    assert.equal(f.amount,''); assert.equal(app.paymentPeriodPayload(scope).purpose,'other');
    if (scope !== 'tenantPayment') {
      f.rentPeriodKey = 'historical'; app.syncPaymentPeriodAmount(scope);
      assert.equal(f.amount,''); f.historicalMonth = '2019-11';
      assert.equal(app.paymentPeriodPayload(scope).isHistorical,true);
    }
  });
  test(scope + ': missing deposit evidence does not invent a deposit or hide reconciled rent', async () => {
    const app = fixture(), unknown = {...lease,pending_deposit_total:null};
    app.tenant.activeLease = app.propertyUnit.currentLease = unknown;
    app.payments.leases = [unknown];
    await open(app);
    assert.equal(app.paymentOptions(scope).some(o => o.key === 'deposit'),false);
    assert.equal(app.paymentPeriodForm(scope).amount,400.45);
  });
}
test('no RPC rows for paid/void → no invented regular periods; future amount uses the returned adjusted charge', async () => {
  const advance = {...row, period_start:'2099-01-01',due_date:'2099-01-05',charged:500,verified_paid:100};
  const app = fixture([advance]); await scopes.manualPayment(app);
  const form = app.payments.manualForm, opt = app.manualPaymentPeriodOptions();
  assert.equal(form.rentPeriodKey,''); assert.equal(opt.filter(o=>o.start).length,1);
  assert.equal(opt[0].status,'advance'); form.rentPeriodKey = advance.period_start;
  app.syncPaymentPeriodAmount('manualPayment'); assert.equal(form.amount,400);
  app.rentPeriods = async () => []; await app.openManualPaymentForPending({leaseId:'A',periodStart:row.period_start,amountPending:900});
  assert.equal(app.payments.manualForm.rentPeriodKey,''); assert.equal(app.payments.manualForm.amount,'');
  assert.match(app.paymentRentNote('manualPayment'), /no longer available/);
});
test('nulls, duplicates, mismatched lease and reconciliation flags fail closed; read error is explained', async () => {
  for (const rows of [[{...row,verified_paid:null}], [row,row], [{...row,lease_id:'B'}], [row,{...row,review_reason:'Check records.'}]]) {
    const app = fixture(rows); await scopes.tenantPayment(app);
    assert.equal(app.tenantPaymentPeriodOptions().filter(o=>o.start).length,0);
    assert.match(app.paymentRentNote('tenantPayment'),/reconciliation/);
  }
  const app = fixture(); app.rentPeriods = async () => {throw Error('temporary failure')}; await scopes.unitPayment(app);
  assert.equal(app.unitPaymentPeriodOptions().filter(o=>o.start).length,0); assert.match(app.paymentRentNote('unitPayment'),/could not be loaded/);
});
test('lease switch discards the old result; user edits made during loading survive completion', async () => {
  const app = fixture(), b = {...lease,id:'B'}; app.payments.leases.push(b);
  let release; app.rentPeriods = () => new Promise(resolve => {release=resolve});
  const first = scopes.manualPayment(app); const form = app.payments.manualForm;
  form.leaseId = 'B'; app.rentPeriods = async () => [{...row,lease_id:'B',charged:900,verified_paid:50}];
  await app.handleManualPaymentLeaseChange(); assert.equal(form.amount,850); release([row]); await first;
  assert.equal(form.rentSchedule.leaseId,'B'); assert.equal(form.amount,850);
  app.rentPeriods = () => new Promise(resolve => {release=resolve});
  form.leaseId = 'A';
  const second = app.handleManualPaymentLeaseChange(); form.rentPeriodKey='other'; form.amount=123;
  release([row]); await second; assert.equal(form.rentSchedule.leaseId,'A'); assert.equal(form.rentPeriodKey,'other'); assert.equal(form.amount,123);
});
test('no scoped RPC or form options for an ended tenant lease', async () => {
  const app = fixture(); app.tenant.activeLease = {...lease,status:'ended'};
  app.rentPeriods = () => {throw new Error('unexpected request')};
  await scopes.tenantPayment(app);
  assert.equal(app.tenantPaymentPeriodOptions().length,0);
  assert.equal(app.tenant.paymentForm.rentSchedule,null);
});
