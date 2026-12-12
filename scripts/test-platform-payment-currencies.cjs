// Run with @electric-sql/pglite available, like test-payment-review.cjs.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const read = name => fs.readFileSync(path.join(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const migration = read('supabase/migrations/20261208130003_platform_payment_currencies.sql').trim();
const html = read('client.html');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(body => body.includes('function mushavoApp()'));

function fixture() {
  const writes = [], receipt = [];
  const db = { from: table => ({
    insert(data) { writes.push({ table, data }); return {}; },
    update(data) { writes.push({ table, data }); return { eq: () => ({}) }; },
  }) };
  class PDF {
    text(text) { receipt.push(text); }
    setFont() {} setFontSize() {} setDrawColor() {} setLineWidth() {} line() {} save() {}
  }
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window: { supabase: { createClient: () => db }, jspdf: { jsPDF: PDF } },
  });
  app.profile = { id: 'operator', role: 'super_admin' };
  Object.assign(app, { confirmRecentSignIn: async () => true, $nextTick() {}, recordAuditEvent() {}, loadSuperAdminData() {} });
  return { app, writes, receipt };
}

test('totals and history: group by snapshot, not payer country; never add unknown amounts', () => {
  const { app } = fixture();
  const now = new Date().toISOString().slice(0, 10);
  app.admin.financePayments = [
    { amount_paid: 19, currency_code: 'MYR', country_id: 'my', paid_at: now },
    { amount_paid: 4, currency_code: 'USD', country_id: 'my', paid_at: now },
    { amount_paid: 0.15, currency_code: 'USD', country_id: 'my', paid_at: '2000-01-01' },
    { amount_paid: 9, currency_code: null, pricing_plan: { currency_code: 'MYR' }, country_id: 'my', paid_at: now },
    { amount_paid: 91, currency_code: null, country_id: 'my', paid_at: '2000-01-01' },
  ];
  app.admin.countries = [{ id: 'my', currency_code: 'MYR' }];
  app.admin.selectedCountryId = 'all';
  const gross = app.platformPaymentTotals(app.selectedAdminFinancePayments());
  assert.equal(gross, 'MYR 19.00 · USD 4.15 · 2 payments with unrecorded currency');
  assert.equal(app.platformPaymentTotals(app.adminCountryBreakdown()[0].payments), gross);
  // A missing cash report must not silently present positive legacy receipts as net.
  assert.equal(app.adminCashTotal('net'), 'Cash totals unavailable');
  app.admin.cashReport = { viewer: 'operator', rows: [
    { country: 'all', period: 'month', currency: 'USD', gross: '4.00', refunded: '9.00', net: '-5.00', receipt_count: 1, refund_count: 1 },
    { country: 'all', period: 'month', currency: null, receipt_count: 1, refund_count: 0 }
  ] };
  assert.equal(app.adminCashTotal('net','month'), 'USD -5.00 · 1 with unrecorded currency');
  assert.equal(app.adminCashTotal('refunded','month'), 'USD 9.00');
  assert.equal(app.adminCashTotal('gross','month'), 'USD 4.00 · 1 with unrecorded currency');
  assert.equal(app.platformPaymentTotals([]), 'No payments');
});

test('new entry suggests a stored plan currency, then configured payer market, or asks explicitly', async () => {
  const { app, writes } = fixture();
  app.admin.landlords = [{ profile_id: 'payer', country_id: 'my' }];
  Object.assign(app.admin.financeForm, { payerType: 'landlord', accountId: 'payer' });
  const plan = { id: 'plan', currency_code: 'USD', plan_key: 'growth', plan_name: 'Growth' };
  app.findAdminFinancePlanOption = () => ({ plan, cycle: 'monthly', amount: 19 });
  app.admin.countries = [{ id: 'my', currency_code: 'MYR' }];
  app.applyAdminFinancePlanSelection();
  assert.equal(app.admin.financeForm.currencyCode, 'USD');
  plan.id = ''; // synthetic fallback plan does not prove a receipt currency
  app.applyAdminFinancePlanSelection();
  assert.equal(app.admin.financeForm.currencyCode, 'MYR');
  app.admin.countries = [];
  app.applyAdminFinancePlanSelection();
  assert.equal(app.admin.financeForm.currencyCode, '');
  await app.recordPlatformPayment();
  assert.equal(writes.length, 0);
  app.admin.financeForm.currencyCode = 'mxn'; // explicitly confirmed receipt code
  await app.recordPlatformPayment();
  assert.equal(writes.length, 1);
  assert.equal(writes[0].data.currency_code, 'MXN');
  assert.equal(writes[0].data.amount_paid, 19);
  assert.equal(writes[0].data.landlord_id, 'payer');
});

test('edit preserves snapshots and original recorder; verified legacy currency is opt-in', async () => {
  for (const [stored, entered, expected] of [[null, '', undefined], [null, 'MYR', 'MYR'], ['USD', 'USD', undefined]]) {
    const { app, writes } = fixture();
    const pay = { id: 'pay', payer_type: 'landlord', landlord_id: 'payer', amount_paid: 32,
      billing_cycle: 'monthly', currency_code: stored, recorded_by: 'other', plan_name: 'Retired' };
    app.admin.landlords = [{ profile_id: 'payer', country_id: 'different-country' }];
    app.findAdminFinancePlanOption = () => null; // old plan no longer offered
    app.editPlatformPayment(pay);
    assert.equal(app.admin.financeForm.currencyCode, stored || '');
    app.admin.financeForm.currencyCode = entered;
    app.admin.financeForm.notes = 'Correction';
    await app.recordPlatformPayment();
    assert.equal(writes.length, 1);
    const data = writes[0].data;
    assert.equal(data.currency_code, expected);
    for (const key of ['country_id', 'pricing_plan_id', 'plan_key', 'plan_name', 'billing_cycle', 'recorded_by']) {
      assert.ok(!Object.hasOwn(data, key), key);
    }
  }
});

test('PDF receipt uses the original payment currency or a clear unknown label', () => {
  for (const [code, expected] of [['USD', 'USD 19.00'], ['MYR', 'MYR 19.00'], [null, '19.00 (currency unrecorded)']]) {
    const { app, receipt } = fixture();
    app.downloadPlatformReceipt({ id: 'abc', amount_paid: 19, currency_code: code, pricing_plan: { currency_code: 'USD' } });
    assert.ok(receipt.includes(expected), app.admin.error || expected);
  }
});

test('SQL parity, rerun safety, mandatory new currency, one-time historical classification', async () => {
  for (const file of ['rentradar_loop1_schema.sql', 'existing_database_patch.sql']) assert.ok(read(file).includes(migration), file);
  const db = new PGlite();
  try {
    await db.exec("create table public.platform_payments(id int primary key, amount_paid numeric, notes text); insert into public.platform_payments values (1,19,'original')");
    await db.exec(migration); await db.exec(migration);
    const rows = () => db.query('select * from public.platform_payments order by id').then(x => x.rows);
    assert.equal((await rows())[0].currency_code, null);
    await db.exec("update public.platform_payments set notes='corrected' where id=1");
    await assert.rejects(db.exec('insert into public.platform_payments(id,amount_paid) values(2,1)'), /currency/i);
    await assert.rejects(db.exec("insert into public.platform_payments values(2,1,null,'1XX')"), /currency/i);
    await db.exec("update public.platform_payments set currency_code='MYR' where id=1; insert into public.platform_payments values(2,4,null,'USD')");
    await assert.rejects(db.exec("update public.platform_payments set currency_code='USD' where id=1"), /cannot be changed/i);
    await assert.rejects(db.exec('update public.platform_payments set currency_code=null where id=2'), /cannot be changed/i);
    await db.exec(migration);
    assert.deepEqual((await rows()).map(x => x.currency_code), ['MYR', 'USD']);
  } finally { await db.close(); }
});
