// Use the real Payments loader with synthetic two-decimal rent periods.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');
const html = readFileSync(join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(script => script.includes('function mushavoApp()'));
const program = new vm.Script(source+'\nmushavoApp()');
const lease = {id:'active',currency_code:'USD',status:'active',tenant_id:'tenant',landlord_id:'owner'};
const period = {lease_id:lease.id,currency_code:'USD',period_start:'2020-01-01',charged:850.10,verified_paid:100.04,submitted:750.06};

async function payments(active, ended = []) {
  const db = {
    from(table) {
      return {
        select() { return this; }, eq() { return this; },
        order() { return {data:table === 'leases' ? [lease] : []}; }
      };
    },
    rpc(name) {
      const rows = {get_active_rent_periods:active,get_ended_lease_rent:ended}[name];
      assert.ok(rows,'Unexpected RPC '+name);
      return {order() { return this; }, range(start,end) { return {data:rows.slice(start,end+1)}; }};
    }
  };
  const app = program.runInNewContext({window:{supabase:{createClient:() => db}}});
  app.profile = {id:'owner',role:'landlord'};
  await app.loadPaymentsData();
  assert.equal(app.payments.error,'');
  assert.equal(app.payments.endedError,'');
  return app;
}

for (const [caseName,submitted,status,coverage] of [
  ['exact proof',750.06,'awaiting_review',750.06],
  ['a cent short','750.05','partially_submitted',750.05],
  ['over the balance','750.07','awaiting_review',750.06],
  ['no proof',0,'overdue',0]
]) {
  test('rent of 850.10 less 100.04 verified with '+caseName,async () => {
    const app = await payments([{...period,submitted}]);
    const [row] = app.pendingRentPayments();
    assert.equal(row.status,status);
    assert.equal(row.monthlyRent,850.10);
    assert.equal(row.verifiedPaid,100.04);
    assert.equal(row.submittedAmount,coverage);
    assert.equal(row.amountPending,750.06);
    assert.equal(app.pendingRentStats().total,750.06);
    assert.equal(app.pendingRentStats().awaitingReview,coverage ? 1 : 0);
  });
}

test('a one-cent remainder survives two-decimal input strings near the column maximum',async () => {
  const app = await payments([{...period,charged:'9999999999.99',verified_paid:'9999999999.98',submitted:'0.01'}]);
  const [row] = app.pendingRentPayments();
  assert.equal(row.status,'awaiting_review');
  assert.equal(row.amountPending,0.01);
  assert.equal(row.submittedAmount,0.01);
});

test('totals use the server balance for ended periods and sum exact cents across payments',async () => {
  const app = await payments([{...period,charged:0.30,verified_paid:0.20,submitted:0.10}],
    [{...period,lease_id:'ended',tenant_id:'former',charged:'0.30',verified_paid:'0.10',submitted:'0.19',amount_pending:'0.20'}]);
  assert.equal(app.payments.activeRows[0].amountPending,0.10);
  assert.equal(app.payments.endedRows[0].amountPending,0.20);
  assert.equal(app.payments.endedRows[0].status,'partially_submitted');
  assert.deepEqual({...app.pendingRentStats()},{total:0.30,tenants:2,periods:2,awaitingReview:2});
});

test('paid and void periods omitted by the RPC stay absent, and reconciliation flags stay outside totals',async () => {
  const app = await payments([]);
  assert.equal(app.pendingRentPayments().length,0);
  const flagged = await payments([{...period,review_reason:'Review required.'}]);
  assert.equal(flagged.payments.activeReview.length,1);
  assert.equal(flagged.pendingRentStats().total,0);
});

test('amounts in different currencies and old unrecorded balances have separate totals', async () => {
  const app = await payments([period],[{...period,lease_id:'old',currency_code:'ZAR',amount_pending:50},
    {...period,lease_id:'unknown',currency_code:null,amount_pending:2000}]);
  assert.equal(app.pendingRentStats().total,null);
  assert.equal(app.pendingRentTotals(),'USD 750.06 · ZAR 50.00 · Currency unrecorded (1)');
});
